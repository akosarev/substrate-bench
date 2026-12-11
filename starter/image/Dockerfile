# Agent image for the starter kit: Claude Code, git, gh, python3, and a small task inbox.
# Build it from this folder:  docker build -t "$REGISTRY/starter-agent:v1" .
FROM node:26-bookworm-slim
# Pinned on purpose: a new Claude Code release must never change a running kit by itself.
ARG CLAUDE_VERSION=2.1.326
RUN apt-get update && apt-get install -y --no-install-recommends \
      git ca-certificates curl python3 gh tini \
    && rm -rf /var/lib/apt/lists/*
RUN useradd -m -u 1000 -s /bin/bash agent 2>/dev/null || useradd -m -s /bin/bash agent
USER agent
RUN curl -fsSL https://claude.ai/install.sh | bash -s "$CLAUDE_VERSION" && ~/.local/bin/claude --version
USER root
# Claude lives root-owned, outside the agent's home.
RUN install -m 0755 "$(readlink -f /home/agent/.local/bin/claude)" /usr/local/bin/claude \
    && rm -rf /home/agent/.local && /usr/local/bin/claude --version
RUN mkdir -p /work && chown agent /work
COPY agent-run.sh inbox.py /usr/local/bin/
COPY ask.py /usr/local/bin/ask
RUN chmod 0755 /usr/local/bin/agent-run.sh /usr/local/bin/inbox.py /usr/local/bin/ask
USER agent
ENTRYPOINT ["/usr/local/bin/agent-run.sh"]
