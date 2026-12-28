#!/bin/bash
cd /home/container || exit 1

# Configure colors
CYAN='\033[0;36m'
RESET_COLOR='\033[0m'

# Print Current Java Version
java -version

# Set environment variable that holds the Internal Docker IP
INTERNAL_IP=$(ip route get 1 | awk '{print $(NF-2);exit}')
export INTERNAL_IP

# Replace Startup Variables
# shellcheck disable=SC2086
MODIFIED_STARTUP=$(echo -e ${STARTUP} | sed -e 's/{{/${/g' -e 's/}}/}/g')
echo -e "${CYAN}STARTUP /home/container: ${MODIFIED_STARTUP} ${RESET_COLOR}"

# Our anti-bot, only where the node has it for this server. Every other server software ends with an error on the option, so any doubt means
# nothing.
antibot_option() {
  local plugin=/opt/atbp-antibot/paper.jar jar="$1" startup="$2" folder main game before after
  [ -r "$plugin" ] && [ -f "$jar" ] || return 0
  case "$startup" in *"-jar $jar"*) ;; *) return 0 ;; esac
  # The option goes behind the whole line. Behind another command it would belong to that one.
  before="${startup%%"-jar $jar"*}" after="${startup#*"-jar $jar"}"
  case "$after" in *[\;\&\|\<\>\#]*)
    # Some eggs pick the jar in one $(if ...) that ends the line. What it prints belongs to the same java command, so behind it is still right.
    case "$before" in *'$(if [[ -f '"$jar"' ]]; then printf %s "') ;; *) return 0 ;; esac
    case "$after" in *'; fi)') ;; *) return 0 ;; esac
    case "${after%'; fi)'}" in *'fi)'* | *\#*) return 0 ;; esac ;;
  esac
  jar="$(readlink -f -- "$jar")" && folder="$(mktemp -d)" || return 0
  main="" game=""
  if (cd "$folder" && timeout 20 jar --extract --file "$jar" META-INF/main-class META-INF/patches.list META-INF/versions.list version.json) 2>/dev/null; then
    # Spigot is packed by the same launcher, with the same main class. Only the name of the server jar inside tells them apart.
    [ -f "$folder/META-INF/patches.list" ] && [ -s "$folder/META-INF/versions.list" ] &&
      ! grep -qiE '(spigot|craftbukkit)-[^/]*$' "$folder/META-INF/versions.list" && main="$(cat "$folder/META-INF/main-class" 2>/dev/null)"
    game="$(sed -n 's/^[[:space:]]*"id"[[:space:]]*:[[:space:]]*"\([0-9.]*\)".*/\1/p' "$folder/version.json" 2>/dev/null | head -n 1)"
  fi
  rm -rf -- "$folder"
  [ "$main" = org.bukkit.craftbukkit.Main ] && [ -n "$game" ] || return 0
  [ "$(printf '%s\n' 1.21.8 "$game" | sort -V | head -n 1)" = 1.21.8 ] || return 0
  printf ' --add-plugin=%s' "$plugin"
  # A second plugin of ours, only on servers it is switched on for: its service makes this socket.
  [ -r /opt/atbp-antibot/anticheat.jar ] && [ -S /run/atbp-antibot/anticheat/recorder.sock ] && printf ' --add-plugin=%s' /opt/atbp-antibot/anticheat.jar
  return 0
}

# A Velocity proxy has no such option. This puts our jar into its plugins folder at every start, and takes it away when the anti-bot is off for
# this server. Not as a mount: a folder of that name, or a file in place of "plugins", would keep the container from being made at all.
antibot_proxy() {
  local plugin=/opt/atbp-antibot/velocity.jar copy=plugins/ATBP-AntiBot.jar jar="$1" startup="$2" folder main version new
  if [ ! -r "$plugin" ]; then
    # Only our own: the file with the build id is in no other jar.
    [ -f "$copy" ] && [ -n "$(timeout 20 jar --list --file "$copy" core.id 2>/dev/null)" ] && rm -f -- "$copy"
    return 0
  fi
  [ -f "$jar" ] || return 0
  case "$startup" in *"-jar $jar"*) ;; *) return 0 ;; esac
  jar="$(readlink -f -- "$jar")" && folder="$(mktemp -d)" || return 0
  (cd "$folder" && timeout 20 jar --extract --file "$jar" META-INF/MANIFEST.MF) 2>/dev/null
  main="$(sed -n 's/^Main-Class: *\([^[:space:]]*\).*/\1/p' "$folder/META-INF/MANIFEST.MF" 2>/dev/null)"
  version="$(sed -n 's/^Implementation-Version: *\([0-9.]*\).*/\1/p' "$folder/META-INF/MANIFEST.MF" 2>/dev/null)"
  rm -rf -- "$folder"
  [ "$main" = com.velocitypowered.proxy.Velocity ] && [ -n "$version" ] || return 0
  [ "$(printf '%s\n' 3.4 "$version" | sort -V | head -n 1)" = 3.4 ] || return 0
  cmp -s -- "$plugin" "$copy" 2>/dev/null && return 0
  mkdir -p plugins 2>/dev/null && new="$(mktemp plugins/.atbp-antibot.XXXXXX 2>/dev/null)" || return 0
  # Renamed into place, or a full disk would leave half a jar.
  cp -- "$plugin" "$new" 2>/dev/null && chmod 644 -- "$new" && mv -fT -- "$new" "$copy" 2>/dev/null || rm -f -- "$new"
  return 0
}

ANTIBOT=""
if [ -d /opt/atbp-antibot ] || [ -f plugins/ATBP-AntiBot.jar ]; then
	FULL_STARTUP="${MODIFIED_STARTUP//'${SERVER_JARFILE}'/$SERVER_JARFILE}"
	antibot_proxy "$SERVER_JARFILE" "$FULL_STARTUP"
	ANTIBOT="$(antibot_option "$SERVER_JARFILE" "$FULL_STARTUP")"
fi

# Run the Server
# shellcheck disable=SC2086
eval ${MODIFIED_STARTUP}${ANTIBOT}
