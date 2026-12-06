FROM ubuntu:26.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update -qq \
    && apt-get install -y -qq --no-install-recommends \
        gcobol gcobol-15 make socat jq curl util-linux ca-certificates \
        gcovr shellcheck git sudo \
    && rm -rf /var/lib/apt/lists/*

# Non-root user for the workspace.
RUN useradd --create-home --shell /bin/bash --groups sudo vscode \
    && echo 'vscode ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/vscode

USER vscode
WORKDIR /workspaces/couple-relay
