#!/bin/bash
# curl-free health check: GET /healthz over /dev/tcp, expects HTTP 200.
# Sends "Host: localhost": with any allow-host configured the relay rejects
# other Host values, and docker/entrypoint.sh always allows localhost then.
exec 3<>"/dev/tcp/127.0.0.1/${PORT:-8787}" || exit 1
printf 'GET /healthz HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n' >&3
IFS= read -r -t 4 status <&3 || exit 1
case "$status" in *" 200 "*) exit 0 ;; *) exit 1 ;; esac
