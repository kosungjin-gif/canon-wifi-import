#!/bin/zsh
cd "$(dirname "$0")"
./canon-wifi-import "$@"
echo; read "?엔터를 누르면 창이 닫힙니다…"
