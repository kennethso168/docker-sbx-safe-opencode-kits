FROM dhi.io/sbx-templates:shell-docker

USER root
COPY --from=oven/bun:distroless /usr/local/bin/bun /usr/local/bin/bun

USER agent
ENV BUN_INSTALL_GLOBAL_DIR=/home/agent/.bun/install/global
ENV PATH="/home/agent/.bun/install/global/node_modules/.bin:${PATH}"

WORKDIR /home/agent/.bun/install/global

COPY package.json bun.lock ./
RUN bun install --frozen-lockfile

WORKDIR /home/agent
ENTRYPOINT ["opencode"]
