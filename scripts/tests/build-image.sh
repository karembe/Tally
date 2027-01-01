#!/usr/bin/env bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export PATH="$scratch:$PATH"
export REMOVAL_LOG="$scratch/removed"
export STUB_DIR="$scratch"
export TALLY_REGISTRY=tally-registry:5000 BUILDKIT_HOST=tcp://tally-buildkit:1234 CI_COMMIT_SHA
CI_COMMIT_SHA=$(git rev-parse HEAD)
cd "$scratch"

cat > buildctl <<'STUB'
#!/bin/sh
set -eu
test "$BUILDKIT_HOST" = tcp://tally-buildkit:1234
test "$*" = "build --frontend dockerfile.v0 --local context=app --local dockerfile=app --output type=image,name=tally-registry:5000/tally:$CI_COMMIT_SHA,push=true,registry.insecure=true --metadata-file ${11}"
cp metadata.json "${11}"
STUB
chmod +x buildctl

hex=$(printf '%064d' 1)
printf '{\n  "containerimage.digest": "sha256:%s"\n}\n' "$hex" > metadata.json
sh "$root/scripts/build-image.sh"
printf 'IMAGE_DIGEST=sha256:%s\n' "$hex" | cmp - build.env

for invalid in "sha256:${hex:1}" "sha256:${hex}g" "$hex" "sha256:${hex:1}A"; do
    printf '{\n  "containerimage.digest": "%s"\n}\n' "$invalid" > metadata.json
    if sh "$root/scripts/build-image.sh" 2>error; then
        echo "Build accepted invalid digest $invalid" >&2
        exit 1
    fi
    test ! -e build.env
    grep -q 'did not contain a valid SHA-256' error
done
printf '{\n  "containerimage.digest": "sha256:%s",\n  "containerimage.digest": "sha256:%s"\n}\n' "$hex" "$hex" > metadata.json
if sh "$root/scripts/build-image.sh" 2>error; then
    echo 'Build accepted multiple digest lines' >&2
    exit 1
fi

cat > docker <<'STUB'
#!/bin/sh
set -eu
case "$1 $2" in
    'container ls'|'volume ls') printf '%s\n' other-project tally-registry tally-buildkit tally-ci-cache ;;
    'container inspect')
        case "$3" in
            --format) printf 'project=%s %s-id\n' "${CONTAINER_OWNER:-tally}" "${5#tally-}" ;;
            buildkit-id) cat "$STUB_DIR/builder.json" ;;
            *) exit 1 ;;
        esac ;;
    'volume inspect')
        if test -f "$STUB_DIR/replaced"; then VOLUME_OWNER=other; fi
        printf 'project=%s %s\n' "${VOLUME_OWNER:-tally}" "$5" ;;
    'container rm')
        echo "$*" >> "$REMOVAL_LOG"
        if test "${REPLACE_CACHE:-}" = yes; then touch "$STUB_DIR/replaced"; fi ;;
    'volume rm') echo "$*" >> "$REMOVAL_LOG" ;;
    'network ls') echo tally-ci ;;
    'network inspect')
        if test "$3" = --format; then echo 'project=tally network-id'; else echo tally-registry; fi ;;
    'start registry-id'|'exec registry-id'|'exec buildkit-id') ;;
    'start buildkit-id') touch "$STUB_DIR/started" ;;
    *) exit 1 ;;
esac
STUB
chmod +x docker

for conflict in CONTAINER_OWNER VOLUME_OWNER; do
    if env "$conflict=unlabelled" make -s -C "$root" ci-clean >error 2>&1; then
        echo "Cleanup accepted a conflict in $conflict" >&2
        exit 1
    fi
    grep -q 'without project=tally ownership' error
    test ! -e removed
done
make -s -C "$root" ci-clean
printf 'container rm -f buildkit-id\nvolume rm tally-buildkit\nvolume rm tally-ci-cache\n' | cmp - removed

rm removed
if REPLACE_CACHE=yes make -s -C "$root" ci-clean >error 2>&1; then
    echo 'Cleanup accepted a replacement cache owned by another project' >&2
    exit 1
fi
grep -q 'without project=tally ownership' error
printf 'container rm -f buildkit-id\n' | cmp - removed
rm replaced

image=$(awk '/name: moby\/buildkit:/ {print $2}' "$root/.gitlab-ci.yml")
cat > valid.json <<JSON
[{
  "Config": {
    "Image": "$image", "User": "1000:1000", "Entrypoint": ["rootlesskit","buildkitd"],
    "Cmd": ["--config","/etc/buildkit/tally.toml","--addr","tcp://0.0.0.0:1234",
            "--oci-worker-no-process-sandbox","--oci-worker-snapshotter=native"]
  },
  "HostConfig": {
    "Privileged": false, "PublishAllPorts": false, "PortBindings": {}, "NetworkMode": "network-id",
    "SecurityOpt": ["apparmor=rootlesskit","seccomp=unconfined"],
    "Mounts": [
      {"Type":"volume","Source":"tally-buildkit","Target":"/home/user/.local/share/buildkit"},
      {"Type":"bind","Source":"$root/security/buildkitd.toml","Target":"/etc/buildkit/tally.toml","ReadOnly":true}
    ]
  },
  "NetworkSettings": {"Networks": {"tally-ci": {}}}
}]
JSON
for change in '.Config.User = "0"' '.HostConfig.Privileged = true' \
    '.HostConfig.PortBindings = {"1234/tcp":[{"HostPort":"1234"}]}' '.HostConfig.PublishAllPorts = true' \
    '.HostConfig.SecurityOpt = []' '.HostConfig.NetworkMode = "host"' '.Config.Image = "stale"' \
    '.Config.Cmd = []' '.HostConfig.Mounts = []' \
    '.HostConfig.CapAdd = ["SYS_ADMIN"]' '.HostConfig.PidMode = "host"' \
    '.HostConfig.Binds = ["/var/run/docker.sock:/var/run/docker.sock"]' \
    '.NetworkSettings.Networks.bridge = {}'; do
    jq ".[0] |= ($change)" valid.json > builder.json
    if make -s -C "$root" buildkit >error 2>&1; then
        echo "Builder accepted $change" >&2
        exit 1
    fi
    grep -q 'Refusing incompatible tally-buildkit' error
    test ! -e started
done
cp valid.json builder.json
make -s -C "$root" buildkit
test -e started
