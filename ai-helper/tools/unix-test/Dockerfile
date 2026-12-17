# Test image of ai-helper/tools/test-unix-hooks.ps1 (VS Code task "AI Helper: test Unix install + hooks in Docker").
# PowerShell 7 on Ubuntu is what the macOS and Linux zips need. unzip is there to unpack the zip the way a user does,
# socat to give the fake semaphore a pseudo-terminal. The test files are copied in; the zip under test is copied into
# /in by the script (docker cp), so nothing is bind-mounted and it also works with a remote Docker daemon.
# Build it by hand or from the Docker extension (right-click > Build Image): the default build argument is fine.
ARG PWSH_IMAGE=mcr.microsoft.com/powershell:latest
FROM ${PWSH_IMAGE}

RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends unzip socat && rm -rf /var/lib/apt/lists/*
RUN useradd -m -s /bin/bash tester && mkdir -p /in

COPY . /h
# a Windows checkout may have CRLF: a shebang line with a CR cannot run. /usr/sbin/ioreg is the macOS tool, replaced by
# the sample output of a Mac with the semaphore plugged in (only the tests that force the macOS code path call it).
RUN find /h -type f \( -name '*.ps1' -o -name '*.txt' \) -exec sed -i 's/\r$//' {} + && chmod 755 /h/fake-board.ps1 && printf '#!/bin/sh\ncat /h/fixtures/ioreg-board.txt\n' > /usr/sbin/ioreg && chmod 755 /usr/sbin/ioreg

ENTRYPOINT ["pwsh", "-NoProfile", "-File", "/h/run-all.ps1"]
CMD ["-Platform", "mac"]
