#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p .build/module-cache
swiftc -swift-version 6 -target "$(uname -m)-apple-macosx14.0" -module-cache-path .build/module-cache \
    ReferenceDownload.swift ProcessRunner.swift Tests/DownloadTests.swift -o .build/download-tests
.build/download-tests "$@"
