#!/bin/bash
set -euo pipefail
args=("$@")
length=${#args[@]}
[[ "${args[$((length - 2))]}" == -- ]]
link=${args[$((length - 1))]}
metadata=false
format=
safe=false
single=false
ffmpeg=false
cookies=
while (($#)); do
  case "$1" in
    --skip-download) metadata=true ;;
    --audio-format) [[ "$2" == m4a || "$2" == mp3 ]]; format="$2"; shift ;;
    --ignore-config) safe=true ;;
    --no-playlist) single=true ;;
    --ffmpeg-location) [[ "$2" == /* ]]; ffmpeg=true; shift ;;
    --cookies) cookies="$2"; shift ;;
    --) break ;;
  esac
  shift
done
[[ "$safe/$single/$ffmpeg" == true/true/true ]]
if [[ -n "$cookies" ]]; then
  [[ "$cookies" == "$PWD/session.cookies" ]]
  printf 'stub touched staging only\n' >> "$cookies"
fi

case "$link" in
  */drm) echo 'ERROR: This video is DRM protected' >&2; exit 1 ;;
  */auth) echo 'ERROR: Sign in to confirm you are authorized' >&2; exit 1 ;;
  */rate) echo 'ERROR: HTTP Error 429: Too Many Requests' >&2; exit 1 ;;
esac

if $metadata; then
  case "$link" in
    */playlist) printf '{"_type":"playlist","entries":[]}\n' ;;
    */live) printf '{"is_live":true,"id":"live","extractor_key":"Test"}\n' ;;
    */drm-metadata) printf '{"has_drm":true,"id":"protected","extractor_key":"Test"}\n' ;;
    */path) printf '{"id":"../x/y","extractor_key":"../../Test"}\n' ;;
    *) printf '{"id":"sample","extractor_key":"Test"}\n' ;;
  esac
  exit 0
fi

printf 'VR_PROGRESS|downloading|25|100|NA\n'
case "$link" in
  */cancel)
    # A TERM-resistant child keeps stdout open so the SIGKILL fallback is exercised.
    /bin/bash -c 'trap "" TERM; printf "%s\n" "$$" > child.pid; /bin/sleep 20' &
    wait
    ;;
  */slow) sleep 0.7 ;;
  */failed) touch media.mp4.part; exit 3 ;;
esac

extension=mp4
if [[ -n "$format" ]]; then extension=$format; fi
case "$link" in
  */part) touch "media.$extension.part" ;;
  */ytdl) touch "media.$extension.ytdl" ;;
  */empty) touch "media.$extension" ;;
  */html) printf '<html>unavailable</html>' > "media.$extension" ;;
  */symlink) ln -s /etc/hosts "media.$extension" ;;
  */mp3sync) printf '\377\373\220\000\000\000\000\000\000\000\000\000' > "media.$extension" ;;
  *) if [[ "$format" == mp3 ]]; then printf 'ID3\004\000\000\000\000\000\000\000\000\000' > "media.$extension"
     else printf '\000\000\000\030ftypisom\000\000\000\000\n' > "media.$extension"; fi ;;
esac
printf 'VR_POSTPROCESS|started\n'
case "$link" in
  */changed) printf 'VR_MEDIA|{"id":"different","extractor_key":"Test"}\n' ;;
  */path) printf 'VR_MEDIA|{"id":"../x/y","extractor_key":"../../Test"}\n' ;;
  *) printf 'VR_MEDIA|{"id":"sample","extractor_key":"Test"}\n' ;;
esac
