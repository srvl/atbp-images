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

# True for a server jar of the Paper family that our plugin supports.
antibot_paper() {
  local jar folder main="" game=""
  jar="$(readlink -f -- "$1")" && folder="$(mktemp -d)" || return 1
  if (cd "$folder" && timeout 20 jar --extract --file "$jar" META-INF/main-class META-INF/patches.list META-INF/versions.list version.json) 2>/dev/null; then
    # Spigot is packed by the same launcher, with the same main class. Only the name of the server jar inside tells them apart.
    [ -f "$folder/META-INF/patches.list" ] && [ -s "$folder/META-INF/versions.list" ] &&
      ! grep -qiE '(spigot|craftbukkit)-[^/]*$' "$folder/META-INF/versions.list" && main="$(cat "$folder/META-INF/main-class" 2>/dev/null)"
    # A pre-release counts as the version it leads to.
    game="$(sed -nE 's/^[[:space:]]*"id"[[:space:]]*:[[:space:]]*"([0-9.]+)(-(pre|rc)-[0-9]+)?".*/\1/p' "$folder/version.json" 2>/dev/null | head -n 1)"
  fi
  rm -rf -- "$folder"
  [ "$main" = org.bukkit.craftbukkit.Main ] && [ -n "$game" ] && [ "$(printf '%s\n' 1.21.8 "$game" | sort -V | head -n 1)" = 1.21.8 ]
}

# Our anti-bot, only where the node has it for this server. Every other server software ends with an error on the option, so any doubt means
# nothing.
antibot_option() {
  local plugin=/opt/atbp-antibot/paper.jar jar="$1" startup="$2" before after tail
  [ -r "$plugin" ] && [ -f "$jar" ] || return 0
  case "$startup" in *"-jar $jar"*) ;; *) return 0 ;; esac
  # The option goes behind the whole line. Behind another command it would belong to that one.
  before="${startup%%"-jar $jar"*}" after="${startup#*"-jar $jar"}"
  case "$after" in *[\;\&\|\<\>\#]*)
    # Some eggs pick the jar in one $(if ...) that ends the line. What it prints belongs to the same java command, so behind it is still right.
    case "$before" in *'$(if [[ -f '"$jar"' ]]; then printf %s "') ;; *) return 0 ;; esac
    # Plain words like --nogui may follow it.
    tail="${after##*'fi)'}"
    case "$tail" in *[!A-Za-z0-9\ =._-]*) return 0 ;; esac
    after="${after%"$tail"}"
    case "$after" in *'; fi)') ;; *) return 0 ;; esac
    case "${after%'; fi)'}" in *'fi)'* | *\#*) return 0 ;; esac ;;
  esac
  antibot_paper "$jar" || return 0
  printf ' --add-plugin=%s' "$plugin"
  # A second plugin of ours, only on servers it is switched on for: its service makes this socket.
  [ -r /opt/atbp-antibot/anticheat.jar ] && [ -S /run/atbp-antibot/anticheat/recorder.sock ] && printf ' --add-plugin=%s' /opt/atbp-antibot/anticheat.jar
  return 0
}

# Our jar as a file of the server, renamed into place, or a full disk would leave half a jar.
antibot_put() {
  local plugin="$1" copy="$2" new
  cmp -s -- "$plugin" "$copy" 2>/dev/null && return 0
  new="$(mktemp "${copy%/*}/.atbp-antibot.XXXXXX" 2>/dev/null)" || return 0
  cp -- "$plugin" "$new" 2>/dev/null && chmod 644 -- "$new" && mv -fT -- "$new" "$copy" 2>/dev/null || rm -f -- "$new"
  return 0
}

# Takes that file away again. Only our own: the file with the build id is in no other jar.
antibot_take() {
  [ -f "$1" ] && [ -n "$(timeout 20 jar --list --file "$1" core.id 2>/dev/null)" ] && rm -f -- "$1"
  return 0
}

# A Velocity proxy has no such option. This puts our jar into its plugins folder at every start, and takes it away when the anti-bot is off for
# this server. Not as a mount: a folder of that name, or a file in place of "plugins", would keep the container from being made at all.
antibot_proxy() {
  local plugin=/opt/atbp-antibot/velocity.jar copy=plugins/ATBP-AntiBot.jar jar="$1" startup="$2" folder main version
  if [ ! -r "$plugin" ]; then
    antibot_take "$copy"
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
  mkdir -p plugins 2>/dev/null || return 0
  antibot_put "$plugin" "$copy"
}

# A start script of the client that runs the server in a folder of its own: nothing we add to the startup line reaches that server, so our jar goes
# into its plugins folder, like on a proxy.
antibot_folder() {
  local plugin=/opt/atbp-antibot/paper.jar jar="$1" startup="$2" folder copy
  if [ ! -r "$plugin" ]; then
    for copy in */plugins/ATBP-AntiBot.jar; do antibot_take "$copy"; done
    return 0
  fi
  case "$startup" in *"cd /home/container/"[A-Za-z0-9_]*) ;; *) return 0 ;; esac
  folder="${startup#*cd /home/container/}" folder="${folder%%[!A-Za-z0-9._-]*}"
  [ -f "$folder/$jar" ] && [ -d "$folder/plugins" ] && antibot_paper "$folder/$jar" || return 0
  antibot_put "$plugin" "$folder/plugins/ATBP-AntiBot.jar"
}

# A Paper fork in a package of its own. Nobody promises that its start program hands our option on, and a server that does not know it never starts.
# So our jar goes into the plugins folder: at worst the server starts without us. $3 says that the option is used, and both would load us twice.
antibot_fork() {
  local plugin=/opt/atbp-antibot/paper.jar copy=plugins/ATBP-AntiBot.jar jar="$1" startup="$2" folder main game fork=""
  [ -r "$plugin" ] || return 0
  case "$startup" in *"-jar $jar"*)
    if [ -z "$3" ] && [ -f "$jar" ]; then
      jar="$(readlink -f -- "$jar")" && folder="$(mktemp -d)" || return 0
      (cd "$folder" && timeout 20 jar --extract --file "$jar" META-INF/MANIFEST.MF versions.txt golem-loader.properties) 2>/dev/null
      main="$(sed -n 's/^Main-Class: *\([^[:space:]]*\).*/\1/p' "$folder/META-INF/MANIFEST.MF" 2>/dev/null)"
      # GolemPaper downloads the server itself, so its version is not in here.
      [ "$main" = com.golem.loader.Main ] && [ -f "$folder/golem-loader.properties" ] && fork=yes
      if [ "$main" = MultiVersionBootstrap ] && game="$(sort -V "$folder/versions.txt" 2>/dev/null | grep -m 1 -xE '[0-9.]+\s*' | tr -d '[:space:]')" && [ -n "$game" ]; then
        (cd "$folder" && timeout 20 jar --extract --file "$jar" "runtimes/$game/bootstrap.properties") 2>/dev/null
        grep -qE '^mainClass=org\.bukkit\.craftbukkit\.Main\s*$' "$folder/runtimes/$game/bootstrap.properties" 2>/dev/null &&
          [ "$(printf '%s\n' 1.21.8 "$game" | sort -V | head -n 1)" = 1.21.8 ] && fork=yes
      fi
      rm -rf -- "$folder"
    fi ;;
  esac
  if [ -n "$fork" ]; then
    mkdir -p plugins 2>/dev/null && antibot_put "$plugin" "$copy"
  elif [ -f "$copy" ] && [ -n "$(timeout 20 jar --list --file "$copy" plugin.yml 2>/dev/null)" ]; then
    # The one for Velocity has no plugin.yml and stays.
    antibot_take "$copy"
  fi
  return 0
}

ANTIBOT=""
if [ -d /opt/atbp-antibot ] || compgen -G 'plugins/ATBP-AntiBot.jar' >/dev/null || compgen -G '*/plugins/ATBP-AntiBot.jar' >/dev/null; then
	FULL_STARTUP="${MODIFIED_STARTUP//'${SERVER_JARFILE}'/$SERVER_JARFILE}"
	antibot_proxy "$SERVER_JARFILE" "$FULL_STARTUP"
	antibot_folder "$SERVER_JARFILE" "$FULL_STARTUP"
	ANTIBOT="$(antibot_option "$SERVER_JARFILE" "$FULL_STARTUP")"
	antibot_fork "$SERVER_JARFILE" "$FULL_STARTUP" "$ANTIBOT"
fi

# Run the Server
# shellcheck disable=SC2086
eval ${MODIFIED_STARTUP}${ANTIBOT}
