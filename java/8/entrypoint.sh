#!/bin/bash
# Java 8 before 8u372 cannot read a cgroup v2 memory limit. -XX:MaxRAMPercentage would then be a share of the whole
# node's memory, and the server would be killed once its heap outgrew the container.
LIMIT=$(cat /sys/fs/cgroup/memory.max 2>/dev/null)
if [[ ${LIMIT} =~ ^[0-9]+$ ]]; then
    export JAVA_TOOL_OPTIONS="-XX:MaxRAM=${LIMIT}${JAVA_TOOL_OPTIONS:+ ${JAVA_TOOL_OPTIONS}}"
fi

exec /bin/bash /java-entrypoint.sh
