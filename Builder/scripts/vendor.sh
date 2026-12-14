#!/bin/bash
set -euo pipefail

DEVICE="$1"
WORKSPACE="$2"
EXT4=${3:-false}

RED='\033[1;31m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
GREEN='\033[1;32m'

echo -e "${YELLOW}- modifying Vendor"

unwanted_files=("voicecommand" "IFAAService" "MipayService" "SoterService" "TimeService")
dirs=("images/vendor/etc" "images/vendor/app")

for dir in "${dirs[@]}"; do
  for file in "${unwanted_files[@]}"; do
    while IFS= read -r -d '' appsuite; do
      if [ -n "$appsuite" ] && [ -d "$appsuite" ]; then
        echo -e "${YELLOW}- removing: $file from $dir"
        sudo rm -rf "$appsuite"
      fi
    done < <(find "${WORKSPACE}/${DEVICE}/${dir}/" -type d -name "*$file" -print0 2>/dev/null || true)
  done
done

if [[ "$EXT4" == true ]]; then
  for fstab_file in "${WORKSPACE}/${DEVICE}/images/vendor/etc/"fstab.*; do
    [ -f "$fstab_file" ] || continue
    if [[ "$fstab_file" =~ charger_fw_fstab\.qti|charger_fstab\.qti|fstab\.enableswap ]]; then
      continue
    fi
    if [[ "$fstab_file" =~ fstab\.qcom|fstab\.qti|fstab\.default|fstab\.emmc|fstab\.mt[0-9]+ ]]; then
      echo -e "${YELLOW}- Patching ${fstab_file}"
      sudo python3 - "$fstab_file" <<'PY'
from pathlib import Path
import re
import sys

path = Path(sys.argv[1])
lines = path.read_text(encoding="utf-8", errors="ignore").splitlines()
out = []
changed = 0

for line in lines:
    stripped = line.lstrip()
    has_overlay = re.search(r"\boverlay\b", line, flags=re.IGNORECASE) is not None
    is_protected = re.search(r"(camera|audio)", line, flags=re.IGNORECASE) is not None
    already_commented = stripped.startswith("#")

    if has_overlay and not is_protected and not already_commented:
        indent = line[: len(line) - len(stripped)]
        out.append(f"{indent}#{stripped}")
        changed += 1
    else:
        out.append(line)

path.write_text("\n".join(out) + ("\n" if lines else ""), encoding="utf-8")
print(f"  -> Commented {changed} overlay line(s) in {path.name}")
PY
      echo -e "${GREEN}${fstab_file} patched"
    fi
  done
fi

echo -e "${BLUE}- modified vendor"
