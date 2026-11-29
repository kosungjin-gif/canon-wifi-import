#!/bin/zsh
L=com.kyeokyeo.canon-wifi-import
launchctl bootout gui/$(id -u)/$L 2>/dev/null; rm -f ~/Library/LaunchAgents/$L.plist; echo "자동 가져오기 꺼짐"
