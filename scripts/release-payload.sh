#!/usr/bin/env bash

resolve_framework_binary() {
  local framework_path="$1"
  local framework_name="$2"
  local candidates=(
    "$framework_path/Versions/A/$framework_name"
    "$framework_path/Versions/Current/$framework_name"
    "$framework_path/$framework_name"
  )

  local candidate
  for candidate in "${candidates[@]}"; do
    if [[ -f "$candidate" ]]; then
      echo "$candidate"
      return 0
    fi
  done

  return 1
}

# The Wireless Bridge, which axe runs for `axe remote service start bridge` and looks for in an
# AXeVPN folder beside itself: three programs, for Apple silicon, and the scripts that run them.
# Every release has it, so that a Mac with nobody at it needs nothing but axe.
BRIDGE_PROGRAMS=(axe-vpn-host axe-vpn-stack axe-pair-listen)
BRIDGE_SCRIPTS=(server.py bridge.py discovery.py)

# Prints the first part of the bridge that is missing from a payload, and fails if one is.
missing_bridge_part() {
  local payload_dir="$1" part
  for part in "${BRIDGE_PROGRAMS[@]}"; do
    [[ -x "$payload_dir/AXeVPN/$part" ]] || { echo "$part"; return 1; }
  done
  for part in "${BRIDGE_SCRIPTS[@]}"; do
    [[ -f "$payload_dir/AXeVPN/$part" ]] || { echo "$part"; return 1; }
  done
}

# AppleDouble (._*) files break the framework bundle seal: Gatekeeper rejects
# them with "unsealed contents present in the root directory of an embedded
# framework". Signatures are embedded in the Mach-O binaries and _CodeSignature
# directories, so dropping xattrs is safe post-signing.
sanitize_release_payload() {
  local payload_dir="$1"

  find "$payload_dir" -type f \( -name "._*" -o -name ".DS_Store" \) -delete
  # Clear link metadata without following framework links to absent nested bundles.
  xattr -crs "$payload_dir"
}

copy_release_payload() {
  local source_dir="$1"
  local destination_dir="$2"

  if [[ ! -f "${source_dir}/axe" ]]; then
    echo "❌ Error: AXe executable missing from ${source_dir}" >&2
    exit 1
  fi

  if [[ ! -d "${source_dir}/Frameworks" ]]; then
    echo "❌ Error: Frameworks directory missing from ${source_dir}" >&2
    exit 1
  fi

  if [[ ! -d "${source_dir}/AXe_AXe.bundle" ]]; then
    echo "❌ Error: AXe resource bundle missing from ${source_dir}" >&2
    exit 1
  fi

  local missing
  if ! missing="$(missing_bridge_part "$source_dir")"; then
    echo "❌ Error: the Wireless Bridge is missing from ${source_dir} (AXeVPN/${missing}). Run scripts/build.sh bridge." >&2
    exit 1
  fi

  rm -rf "$destination_dir"
  mkdir -p "$destination_dir"
  cp "$source_dir/axe" "$destination_dir/"
  cp -R "$source_dir/Frameworks" "$destination_dir/"
  cp -R "$source_dir/AXe_AXe.bundle" "$destination_dir/"
  cp -R "$source_dir/AXeVPN" "$destination_dir/"
  sanitize_release_payload "$destination_dir"
}
