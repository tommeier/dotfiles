alias delete_unavailable_simulators='xcrun simctl delete unavailable'

# Shut down devices through CoreSimulator without killing Xcode or its services.
close_simulators() {
  xcrun simctl shutdown all
}

reset_simulators_state() {
  [[ ${1:-} == --erase-all ]] || {
    printf '%s\n' 'This erases every simulator. Use reset_simulators_state --erase-all to continue.' >&2
    return 1
  }
  close_simulators && xcrun simctl erase all
}

delete_appium_simulators() {
  local devices device
  devices=$(xcrun simctl list devices) || return 1
  while IFS= read -r device; do
    [[ $device =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$ ]] || continue
    xcrun simctl delete "$device" || return 1
  done < <(awk -F '[()]' '/appiumTest/ {print $2}' <<< "$devices")
}

clear_xcode_data() {
  local dir
  for dir in "$HOME/Library/Developer/Xcode/DerivedData" "$HOME/Library/Caches/com.apple.dt.Xcode"; do
    [[ -d "$dir" ]] || continue
    [[ "$(cd -P -- "$dir" && pwd -P)" == "$dir" ]] || {
      printf 'Skipping linked directory %s\n' "$dir" >&2
      return 1
    }
    find "$dir" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + || return 1
    printf 'Cleared %s\n' "$dir"
  done
}

clear_xcode_archives() {
  local dir="$HOME/Library/Developer/Xcode/Archives"
  [[ -d "$dir" ]] || return 0
  [[ ${1:-} == --delete-all ]] || {
    printf 'Review %s first. Use clear_xcode_archives --delete-all to delete every archive.\n' "$dir" >&2
    return 1
  }
  [[ "$(cd -P -- "$dir" && pwd -P)" == "$dir" ]] || return 1
  find "$dir" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
}
