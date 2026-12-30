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
exclusionFileName="${exclusionFileName:-exclude.txt}"
ownFolderName="${ownFolderName:-.rsync-incremental-backup}"
additionalFlags="${additionalFlags:-}"

if ! mountpoint -q -- "${dst}"; then
        echo "Backup destination is not a mount point: ${dst}" >&2
        exit 1
fi

# Combinate previously defined variables for use (don't touch this)
ownFolderPath="${HOME}/${ownFolderName}"
exclusionFilePath="${ownFolderPath}/${exclusionFileName}"
bak0="${dst}/${pathBak0}"
rotationLockFilePath="${dst}/${rotationLockFileName}"

# Prepare exclusion file
if ! mkdir -p "${ownFolderPath}" || ! touch "${exclusionFilePath}"; then
        echo "Failed to prepare backup exclusion file: ${exclusionFilePath}" >&2
        exit 1
fi

# Prepare backup paths
i=1
while [ "${i}" -le "${backupDepth}" ]
do
        export "bak${i}=${dst}/${pathBakN}/${nameBakN}.${i}"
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
                bak="bak${i}"
                rm -rf "${!bak}"

                # Rotate the previous backups
                while [ "${i}" -gt 0 ]
                do
                        bakNewPath="bak${i}"
                        true "$((i = i - 1))"
                        bakOldPath="bak${i}"
                        if [ -d "${!bakOldPath}" ]
                        then
                                mv "${!bakOldPath}" "${!bakNewPath}"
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

# Do the backup (with mandatory exclusions)
rsync -aAh --timeout="${timeout}" --delete -W --link-dest="${bak1}/" \
        --exclude="${ownFolderName}/" --exclude-from="${exclusionFilePath}" \
        --exclude={"/dev/*","/proc/*","/sys/*","/tmp/*","/run/*","/mnt/*","/media/*","/lost+found"} \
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