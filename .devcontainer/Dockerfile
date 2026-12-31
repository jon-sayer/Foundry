# syntax=docker/dockerfile:1

# Foundry development image. Development only: never deploy it.
#
# The official Ruby image is multi-arch, so Apple Silicon and Intel Macs both
# build natively. Debian 13 (trixie) ships PostgreSQL 17 client packages, so no
# extra apt repository is needed to match the database server.
FROM ruby:3.4.13-slim-trixie

ARG USERNAME=dev
ARG USER_UID=1000
ARG USER_GID=1000

# To upgrade OpenCode, change the version and both checksums together. Digests are
# published at https://github.com/anomalyco/opencode/releases
ARG OPENCODE_VERSION=2.7.0
ARG OPENCODE_SHA256_ARM64=15ed34ebf68256a86b808ccbd99d32e9ab654186487c06d8199acb662edb498a
ARG OPENCODE_SHA256_AMD64=da3079ad0a80fa2c4c751ac5a14e1d6f7877f2529cbc417a039fe563e7171c60

# Published at https://github.com/cli/cli/blob/trunk/docs/install_linux.md
# A mismatch means GitHub rotated its keyring: confirm the new value there first.
ARG GH_KEYRING_SHA256=6084d5d7bd8e288441e0e94fc6275570895da18e6751f70f057485dc2d1a811b

# Provided by BuildKit (arm64 or amd64).
ARG TARGETARCH

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Tools, plus the headers that common Rails native gems compile against.
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        curl \
        git \
        jq \
        less \
        libffi-dev \
        libpq-dev \
        libssl-dev \
        libvips \
        libyaml-dev \
        openssh-client \
        pkg-config \
        postgresql-client-17 \
        procps \
        ripgrep \
        tzdata \
        unzip \
        vim \
        zlib1g-dev \
    && install -d -m 0755 /etc/apt/keyrings \
    && curl -fsSL --retry 3 -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
        https://cli.github.com/packages/githubcli-archive-keyring.gpg \
    && echo "${GH_KEYRING_SHA256}  /etc/apt/keyrings/githubcli-archive-keyring.gpg" | sha256sum -c - \
    && chmod 0644 /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=${TARGETARCH} signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends gh \
    && rm -rf /var/lib/apt/lists/*

# Official OpenCode release binary, verified against its published digest.
RUN case "${TARGETARCH}" in \
        arm64) asset=opencode-linux-arm64.tar.gz; sha256="${OPENCODE_SHA256_ARM64}" ;; \
        amd64) asset=opencode-linux-x64-baseline.tar.gz; sha256="${OPENCODE_SHA256_AMD64}" ;; \
        *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac \
    && curl -fsSL --retry 3 -o /tmp/opencode.tar.gz \
        "https://github.com/anomalyco/opencode/releases/download/v${OPENCODE_VERSION}/${asset}" \
    && echo "${sha256}  /tmp/opencode.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/opencode.tar.gz -C /usr/local/bin opencode \
    && rm /tmp/opencode.tar.gz

# Non-root user without sudo. Every named-volume mount point is created here with the
# right owner, because Docker copies that ownership into a new, empty volume.
RUN groupadd --gid "${USER_GID}" "${USERNAME}" \
    && useradd --uid "${USER_UID}" --gid "${USER_GID}" --create-home --shell /bin/bash "${USERNAME}" \
    && install -d -o "${USERNAME}" -g "${USERNAME}" \
        /workspaces \
        /workspaces/foundry \
        "/home/${USERNAME}/.cache" \
        "/home/${USERNAME}/.config" \
        "/home/${USERNAME}/.local" \
        "/home/${USERNAME}/.local/share" \
        "/home/${USERNAME}/.local/state" \
    && install -d -m 0700 -o "${USERNAME}" -g "${USERNAME}" \
        "/home/${USERNAME}/.config/gh" \
        "/home/${USERNAME}/.config/opencode" \
        "/home/${USERNAME}/.local/share/opencode" \
        "/home/${USERNAME}/.local/state/bash" \
    && chown "${USERNAME}:${USERNAME}" "${GEM_HOME}" \
    && git config --system --add safe.directory /workspaces/foundry \
    && git config --system init.defaultBranch main

ENV EDITOR=vim

USER ${USERNAME}

RUN cat >> ~/.bashrc <<'EOF'

# --- Foundry dev container ---
HISTFILE="$HOME/.local/state/bash/history"
HISTSIZE=10000
HISTFILESIZE=20000
HISTCONTROL=ignoreboth
shopt -s histappend
PROMPT_COMMAND="history -a${PROMPT_COMMAND:+; $PROMPT_COMMAND}"

GIT_PS1_SHOWDIRTYSTATE=1
GIT_PS1_SHOWUNTRACKEDFILES=1
. /usr/lib/git-core/git-sh-prompt
PS1='\[\e[32m\]\u@foundry\[\e[0m\]:\[\e[34m\]\w\[\e[33m\]$(__git_ps1 " (%s)")\[\e[0m\]\$ '
EOF

WORKDIR /workspaces/foundry

CMD ["sleep", "infinity"]
