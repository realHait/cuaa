
#!/usr/bin/env bash

set -uo pipefail

PREFIX="docker.io/ttool"
IMGS=(adguardhome jellyfin jupyterlab nginx openvpnas python qbittorrent samba runner-alpine runner-debian)

# Select images
case "${1:-}" in
    all) SELECTED=("${IMGS[@]}") ;;
    "") 
        for i in "${!IMGS[@]}"; do
            printf "%2d : %s\n" "$((i+1))" "${IMGS[$i]}"
        done
        read -rp "Choose image: " SN
        [[ "$SN" =~ ^[0-9]+$ ]] && ((SN >= 1 && SN <= ${#IMGS[@]})) || exit 1
        SELECTED=("${IMGS[$((SN-1))]}")
        ;;
    -h|--help)
        echo "Usage: $0 [image|all]"
        exit 0
        ;;
    *)
        SELECTED=("$1")
        ;;
esac

# Check builder
if command -v buildah >/dev/null 2>&1; then
    BUD=buildah
elif command -v podman >/dev/null 2>&1; then
    BUD=podman
else
    echo "Buildah or Podman not found."
    exit 1
fi

# Optional squash
SQUASH=()
"$BUD" build --help 2>&1 | grep -q -- '--squash' && SQUASH=(--squash)

# Build images
OK=0
FAIL=0

for image in "${SELECTED[@]}"; do
    dockerfile="${image}_Dockerfile"
    tag="${PREFIX}/${image}:latest"

    [[ -f "$dockerfile" ]] || {
        echo "[SKIP] $dockerfile not found"
        ((FAIL+=1))
        continue
    }

    echo "[BUILD] $tag"

    if "$BUD" build --no-cache "${SQUASH[@]}" -f "$dockerfile" -t "$tag" .; then
        echo "[OK] $tag"
        ((OK+=1))
    else
        echo "[FAIL] $tag"
        ((FAIL+=1))
    fi
done

echo "Total: ${#SELECTED[@]} | Success: $OK | Failed: $FAIL"

(( FAIL == 0 ))
