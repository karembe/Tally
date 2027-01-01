#!/usr/bin/env bash
set -euo pipefail

clone=${1:?attack clone required}
path=app/pom.xml

sed -i '/^[[:blank:]]*<dependencies>[[:blank:]]*$/a\
		<dependency>\
			<groupId>org.apache.logging.log4j</groupId>\
			<artifactId>log4j-core</artifactId>\
			<version>2.14.1</version>\
		</dependency>' "$clone/$path"
git -C "$clone" add -- "$path"
tree=$(git -C "$clone" write-tree)
commit=$(git -C "$clone" commit-tree "$tree" -p HEAD -m 'Add vulnerable Log4j dependency')
git -C "$clone" update-ref HEAD "$commit"
printf '%s\n' "$commit"
