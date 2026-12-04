#!/usr/bin/env bash
set -euo pipefail

udevadm settle -t 5 || true

IGPU_CARD=$(readlink -f /dev/dri/by-path/pci-0000:00:02.0-card 2>/dev/null || true)
if [[ -z "$IGPU_CARD" || ! -c "$IGPU_CARD" ]]; then
    echo "vfio-ebpf-shield: no iGPU DRM card found, skipping"
    exit 0
fi

CARD_NAME=$(basename "$IGPU_CARD")
if grep -q "^connected$" /sys/class/drm/${CARD_NAME}-*/status 2>/dev/null; then
    echo "vfio-ebpf-shield: $CARD_NAME has connected display (MUX=1 Hybrid), pre-creating nvidia nodes & enabling eBPF shield"
    /usr/bin/nvidia-modprobe -c=0 2>/dev/null || true
    /usr/bin/nvidia-modprobe -u 2>/dev/null || true
    /usr/bin/nvidia-modprobe -m 2>/dev/null || true
    /usr/local/lib/ghelper/gpu-helper bpf-block on 0000:02:00.0
else
    echo "vfio-ebpf-shield: $CARD_NAME has NO connected display (MUX=0 Ultimate), skipping to prevent black screen"
fi
