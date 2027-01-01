#!/usr/bin/env bash
#
# The AMCO image for amd64, arm64, ppc64le and s390x.
#
#   image.sh archive CONTEXT REF FILE   build it into an OCI archive
#   image.sh push FILE REF              copy such an archive to a registry
#
# push needs skopeo or crane, logged in to the registry.
set -euo pipefail
case ${1:-} in
archive)
	b=aixshift-build
	docker buildx inspect $b >/dev/null 2>&1 || docker buildx create --name $b --driver docker-container >/dev/null
	docker buildx build --builder $b --provenance=false --platform linux/amd64,linux/arm64,linux/ppc64le,linux/s390x --output "type=oci,dest=$4,name=$3" "$2"
	docker buildx rm $b >/dev/null
	;;
push)
	if command -v skopeo >/dev/null; then
		skopeo copy --all "oci-archive:$2" "docker://$3"
	else
		t=$(mktemp -d)
		trap 'rm -rf "$t"' EXIT
		tar -xf "$2" -C "$t"
		crane push --index "$t" "$3"
	fi
	;;
*)
	sed -n '3,9p' "$0"
	exit 2
	;;
esac
