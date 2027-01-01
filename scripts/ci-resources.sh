#!/usr/bin/env bash
set -euo pipefail

config=$(realpath "$(dirname "$0")/../security/buildkitd.toml")
registry_image=registry:2.8.3@sha256:a3d8aaa63ed8681a604f1dea0aa03f100d5895b6a58ace528858a7b332415373
buildkit_image=moby/buildkit:v0.35.1-rootless@sha256:7d02292556e66feea6d2d89b7ec143503b57e4f59a4efc6b7ece8547e4d3e5be
buildkit_args=(--config /etc/buildkit/tally.toml --addr tcp://0.0.0.0:1234
    --oci-worker-no-process-sandbox --oci-worker-snapshotter=native)

owned_resource() {
    local kind=$1 name=$2 fields=$3 names
    if [[ "$kind" == container ]]; then
        names=$(docker container ls --all --format '{{.Names}}') || return
    else
        names=$(docker "$kind" ls --format '{{.Name}}') || return
    fi
    if ! grep -Fxq "$name" <<< "$names"; then
        return 0
    fi

    local label resource
    read -r label resource < <(docker "$kind" inspect --format "$fields" "$name") || return
    if [[ "$label" != project=tally || -z "$resource" ]]; then
        echo "Refusing $kind $name without project=tally ownership" >&2
        return 1
    fi
    printf '%s\n' "$resource"
}

container_id() {
    owned_resource container "$1" 'project={{index .Config.Labels "project"}} {{.Id}}'
}

volume_name() {
    owned_resource volume "$1" 'project={{index .Labels "project"}} {{.Name}}'
}

ensure_volume() {
    local name
    name=$(volume_name "$1")
    if [[ -z "$name" ]]; then
        docker volume create --label project=tally "$1" >/dev/null
        name=$(volume_name "$1")
        test "$name" = "$1"
    fi
}

check_builder() {
    docker container inspect "$1" | jq -e --arg image "$buildkit_image" --arg network "$2" --arg config "$config" \
        --args '.[0]
        | .Config.Image == $image
        and .Config.User == "1000:1000"
        and .Config.Entrypoint == ["rootlesskit", "buildkitd"]
        and .Config.Cmd == $ARGS.positional
        and .HostConfig.Privileged == false
        and .HostConfig.PublishAllPorts == false
        and (.HostConfig.PortBindings // {}) == {}
        and (.HostConfig.CapAdd // []) == []
        and (.HostConfig.Devices // []) == []
        and (.HostConfig.Binds // []) == []
        and (.HostConfig.VolumesFrom // []) == []
        and (.HostConfig.PidMode // "") == ""
        and (.HostConfig.SecurityOpt // [] | sort) == ["apparmor=rootlesskit", "seccomp=unconfined"]
        and (.HostConfig.NetworkMode | IN($network, "tally-ci"))
        and (.NetworkSettings.Networks | keys) == ["tally-ci"]
        and (.HostConfig.Mounts // [] | map([.Type, .Source, .Target, .ReadOnly // false]) | sort) == [
            ["bind", $config, "/etc/buildkit/tally.toml", true],
            ["volume", "tally-buildkit", "/home/user/.local/share/buildkit", false]
        ]' -- "${buildkit_args[@]}" >/dev/null || {
        echo 'Refusing incompatible tally-buildkit configuration, run make ci-clean to recreate it' >&2
        return 1
    }
}

start_registry() {
    registry=$(container_id tally-registry)
    ensure_volume tally-registry
    if [[ -z "$registry" ]]; then
        registry=$(docker run -d --name tally-registry --label project=tally --restart unless-stopped \
            -p 127.0.0.1:5000:5000 --mount type=volume,source=tally-registry,target=/var/lib/registry \
            "$registry_image")
    else
        docker start "$registry" >/dev/null
    fi
    timeout 20s bash -c 'until docker exec "$1" wget -q -T 2 -O /dev/null http://127.0.0.1:5000/v2/; do sleep 1; done' \
        _ "$registry" || { echo 'tally-registry did not become ready' >&2; return 1; }
    echo 'registry up on localhost:5000'
}

case "${1:-}" in
    cache)
        ensure_volume tally-ci-cache
        ;;
    registry)
        start_registry
        ;;
    buildkit)
        builder=$(container_id tally-buildkit)
        network=$(owned_resource network tally-ci 'project={{index .Labels "project"}} {{.Id}}')
        if [[ -n "$builder" ]]; then
            check_builder "$builder" "$network"
        fi
        ensure_volume tally-buildkit
        start_registry
        if [[ -z "$network" ]]; then
            network=$(docker network create --label project=tally tally-ci)
        fi
        members=$(docker network inspect "$network" --format '{{range .Containers}}{{println .Name}}{{end}}')
        if ! grep -Fxq tally-registry <<< "$members"; then
            docker network connect "$network" "$registry"
        fi

        if [[ -z "$builder" ]]; then
            builder=$(docker run -d --name tally-buildkit --label project=tally --network "$network" \
                --user 1000:1000 --security-opt apparmor=rootlesskit --security-opt seccomp=unconfined \
                --mount type=volume,source=tally-buildkit,target=/home/user/.local/share/buildkit \
                --mount "type=bind,source=$config,target=/etc/buildkit/tally.toml,readonly" \
                "$buildkit_image" "${buildkit_args[@]}")
        else
            docker start "$builder" >/dev/null
        fi
        if ! timeout 30s bash -c 'until docker exec "$1" buildctl --addr tcp://127.0.0.1:1234 debug workers >/dev/null 2>&1; do sleep 1; done' _ "$builder"; then
            docker logs --tail 20 "$builder" >&2
            echo 'tally-buildkit did not become ready' >&2
            exit 1
        fi
        echo 'rootless builder up on tally-ci'
        ;;
    clean)
        builder=$(container_id tally-buildkit)
        volume_name tally-buildkit >/dev/null
        volume_name tally-ci-cache >/dev/null
        if [[ -n "$builder" ]]; then
            docker container rm -f "$builder"
        fi
        for name in tally-buildkit tally-ci-cache; do
            cache=$(volume_name "$name")
            if [[ -n "$cache" ]]; then
                docker volume rm "$cache"
            fi
        done
        ;;
    *)
        echo 'Usage: ci-resources.sh registry|buildkit|cache|clean' >&2
        exit 2
        ;;
esac
