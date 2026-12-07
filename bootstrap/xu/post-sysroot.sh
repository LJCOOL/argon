# argon-xu-hook v1
argon_p=${ARGON_HOOK_PREFIX:-}
argon_t=${ARGON_HOOK_DEVTEST:--b}
argon_n=0
while ! [ "$argon_t" "$argon_p/dev/mmcblk1p1" ] && [ "$argon_n" -lt 40 ]; do sleep 0.05; argon_n=$((argon_n + 1)); done
if [ "$argon_t" "$argon_p/dev/mmcblk1p1" ] && mkdir -p "$argon_p/argon-tf2" && mount -t vfat -o ro "$argon_p/dev/mmcblk1p1" "$argon_p/argon-tf2"; then
    if [ -f "$argon_p/argon-tf2/boot/argon-supervisor" ] && [ -f "$argon_p/argon-tf2/boot/argon-xu-start" ] && [ -x "$argon_p/argon-tf2/boot/argon-xu-init" ] \
        && "$argon_p/argon-tf2/boot/argon-xu-init" --check >/dev/null 2>&1; then
        exec "$argon_p/argon-tf2/boot/argon-xu-init" --hook
    fi
    umount "$argon_p/argon-tf2"
fi
unset argon_p argon_t argon_n
