#!/bin/zsh
# 下载中断时保留 .part，下次从断点接着下。
url=$1
to=$2
for n in 1 2 3 4 5; do
  curl -fL -C - --retry 3 --retry-delay 5 --connect-timeout 20 --speed-limit 2048 --speed-time 30 --progress-bar \
    -o "$to.part" "$url" >&2 && { mv "$to.part" "$to"; exit $?; }
  [[ $? == 33 ]] && rm -f "$to.part"                      # 服务器不认续传：从头下
  (( n < 5 )) && { echo "  断了，$(( n * 10 )) 秒后接着下（第 $(( n + 1 )) 回）"; sleep $(( n * 10 )); }
done
exit 1
