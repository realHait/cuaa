
#!/usr/bin/env bash
set -uo pipefail

PREFIX="docker.io/ttool"
IMGS=(adguardhome jellyfin jupyterlab nginx openvpnas python qbittorrent samba runner-alpine runner-debian)

case "${1:-}" in
    all) SELECTED=("${IMGS[@]}") ;;
    "") 
        for i in "${!IMGS[@]}"; do printf "%2d : %s\n" "$((i+1))" "${IMGS[i]}"; done
        read -rp "Choose image: " SN
        [[ "$SN" =~ ^[0-9]+$ ]] && ((SN>=1 && SN<=${#IMGS[@]})) || exit 1
        SELECTED=("${IMGS[SN-1]}")
        ;;
    -h|--help) echo "Usage: $0 [image|image...|all]"; exit 0 ;;
    *) SELECTED=("$@") ;;
esac

BUD=$(command -v buildah || command -v podman) || { echo "Buildah/Podman not found"; exit 1; }
SQUASH=()
"$BUD" build --help 2>&1 | grep -q -- '--squash' && SQUASH=(--squash)

OK=0
for image in "${SELECTED[@]}"; do
    if [[ "$image" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ && -f "${image}_Dockerfile" ]] &&
       "$BUD" build --no-cache "${SQUASH[@]}" -f "${image}_Dockerfile" -t "${PREFIX}/${image}:latest" .; then
        echo "[OK] $image"
        ((OK+=1))
    else
        echo "[FAILED] $image"
    fi
done

echo "Total: ${#SELECTED[@]} | Success: $OK | Failed: $((${#SELECTED[@]}-OK))"
((OK == ${#SELECTED[@]}))
