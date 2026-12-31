#!/bin/bash

# v1.2.4

# Configuration variables (change as you wish)
src="/var/home/containers/"
dst="${1:-/var/mnt/backup}"
backupDepth=${backupDepth:-7}
timeout=${timeout:-1800}
pathBak0="${pathBak0:-data}"
rotationLockFileName="${rotationLockFileName:-.rsync-rotation-lock}"
pathBakN="${pathBakN:-backup}"
nameBakN="${nameBakN:-backup}"
additionalFlags="${additionalFlags:-}"
selinuxDomain="${selinuxDomain:-}"

if ! mountpoint -q -- "${dst}"; then
        echo "Backup destination is not a mount point: ${dst}" >&2
        exit 1
fi

if [ -n "${selinuxDomain}" ]; then
        if ! expectedContext=$(matchpathcon -n "${dst}"); then
                echo "Failed to look up SELinux context for: ${dst}" >&2
                exit 1
        fi
        case "${expectedContext}" in
                *:homelab_backup_data_t:*) ;;
                *)
                        echo "Backup destination lacks the homelab SELinux label rule: ${dst}" >&2
                        exit 1
                        ;;
        esac

        selinuxLabelMarker="${dst}/.homelab-backup-selinux-v1"
        if [ ! -e "${selinuxLabelMarker}" ]; then
                echo "Labeling backup filesystem for SELinux"
                if ! restorecon -R -x "${dst}"; then
                        echo "Failed to label backup filesystem: ${dst}" >&2
                        exit 1
                fi
                if ! matchpathcon -V "${dst}" >/dev/null; then
                        echo "Backup destination has an incorrect SELinux label: ${dst}" >&2
                        exit 1
                fi
                if ! touch "${selinuxLabelMarker}"; then
                        echo "Failed to record backup filesystem labeling: ${selinuxLabelMarker}" >&2
                        exit 1
                fi
        fi
        if ! matchpathcon -V "${dst}" >/dev/null; then
                echo "Backup destination has an incorrect SELinux label: ${dst}" >&2
                exit 1
        fi
fi

runRsync() {
        if [ -n "${selinuxDomain}" ]; then
                runcon -t "${selinuxDomain}" /usr/bin/rsync --numeric-ids "$@"
        else
                rsync "$@"
        fi
}

# Combinate previously defined variables for use (don't touch this)
bak0="${dst}/${pathBak0}"
rotationLockFilePath="${dst}/${rotationLockFileName}"

# Prepare backup paths
backupPaths=("${bak0}")
i=1
while [ "${i}" -le "${backupDepth}" ]
do
        backupPaths[i]="${dst}/${pathBakN}/${nameBakN}.${i}"
        export "bak${i}=${backupPaths[i]}"
        true "$((i = i + 1))"
done

printf 'Starting backup: source=%s destination=%s backupDepth=%s\n' "${src}" "${bak0}" "${backupDepth}"

if ! mkdir -p "${dst}/${pathBakN}"; then
        echo "Failed to prepare backup rotation directory: ${dst}/${pathBakN}" >&2
        exit 1
fi

# Rotate backups if last rsync succeeded ..
if [ ! -e "${rotationLockFilePath}" ]
then
        # .. and there is previous data
        if [ -d "${bak0}" ]
        then
                echo "Rotating previous backups"

                true "$((i = i - 1))"

                # Remove the oldest backup if exists
                rm -rf -- "${backupPaths[i]}"

                # Rotate the previous backups
                while [ "${i}" -gt 0 ]
                do
                        bakNewPath="${backupPaths[i]}"
                        true "$((i = i - 1))"
                        bakOldPath="${backupPaths[i]}"
                        if [ -d "${bakOldPath}" ]
                        then
                                mv "${bakOldPath}" "${bakNewPath}"
                        fi
                done

                echo "Backup rotation finished"
        else
                echo "No previous backup to rotate"
        fi
else
        echo "Previous backup failed; skipping rotation"
fi

# Set rotation lock file to detect in next run when backup fails
touch "${rotationLockFilePath}"

echo "Starting rsync"

# Back up application data and user service configuration only.
runRsync -aAh --timeout="${timeout}" --delete -W --link-dest="${bak1}/" \
        --include='/apps/***' \
        --include='/.config/' \
        --include='/.config/containers/' \
        --include='/.config/containers/systemd/***' \
        --include='/.config/systemd/***' \
        --exclude='*' \
        ${additionalFlags} "${src}/" "${bak0}/"

rsyncExitCode=${?}
if [ ${rsyncExitCode} -eq 0 ] || [ ${rsyncExitCode} -eq 24 ]
then
        if [ "${rsyncExitCode}" -eq 24 ]; then
                echo "Backup completed with vanished source files (rsync exit 24)" >&2
        else
                echo "Backup completed successfully"
        fi

        # Clear unneeded partials and lock file
        rm -rf "${rotationLockFilePath}"
        # Update backup directory modification time
        touch -m "${bak0}"
        rsyncFail=0
else
        echo "Backup failed (rsync exit ${rsyncExitCode})" >&2
        rsyncFail=1
fi

exit "${rsyncFail}"