# syntax=docker/dockerfile:1
# dt-factory: WordPress + WP-CLI + PHPUnit + Playwright + opencode in one image.
#
# Ubuntu (glibc, GNU coreutils) is required for GitHub Actions `container:` jobs
# and for Playwright's Chromium.
FROM ubuntu:24.04

ARG DEBIAN_FRONTEND=noninteractive
ARG NODE_MAJOR=22
ARG OPENCODE_VERSION=latest
ARG PLAYWRIGHT_VERSION=latest
ARG PLAYWRIGHT_MCP_VERSION=latest
ARG WP_VERSION=latest
ARG DT_THEME_REPO=DiscipleTools/disciple-tools-theme
ARG DT_THEME_REF=latest

LABEL org.opencontainers.image.source="https://github.com/cairocoder01/dt-factory" \
      org.opencontainers.image.description="Software factory for Disciple.Tools plugins and themes" \
      org.opencontainers.image.licenses="MIT"

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# ── System packages + PHP 8.3 ──────────────────────────────────────────────────
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates curl gnupg git jq unzip zip rsync less procps ripgrep \
        mysql-client \
        php8.3-cli php8.3-mysql php8.3-xml php8.3-mbstring php8.3-curl php8.3-zip \
        php8.3-gd php8.3-intl php8.3-bcmath \
    && rm -rf /var/lib/apt/lists/*

# ── Node.js LTS + GitHub CLI (vendor apt repos) ────────────────────────────────
RUN install -d -m 0755 /etc/apt/keyrings \
    && curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key \
        | gpg --dearmor -o /etc/apt/keyrings/nodesource.gpg \
    && echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_${NODE_MAJOR}.x nodistro main" \
        > /etc/apt/sources.list.d/nodesource.list \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends nodejs gh \
    && rm -rf /var/lib/apt/lists/*

# ── Composer + WP-CLI ──────────────────────────────────────────────────────────
RUN curl -fsSL https://getcomposer.org/installer | php -- --install-dir=/usr/local/bin --filename=composer \
    && curl -fsSL https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar -o /usr/local/bin/wp \
    && chmod +x /usr/local/bin/wp \
    && composer --version && wp --allow-root --version

# ── opencode + Playwright (library for verify, MCP for the agent) ──────────────
ENV PLAYWRIGHT_BROWSERS_PATH=/ms-playwright \
    NODE_PATH=/usr/lib/node_modules \
    COMPOSER_ALLOW_SUPERUSER=1 \
    COMPOSER_NO_INTERACTION=1
RUN npm install -g --no-audit --no-fund \
        "opencode-ai@${OPENCODE_VERSION}" \
        "playwright@${PLAYWRIGHT_VERSION}" \
        "@playwright/mcp@${PLAYWRIGHT_MCP_VERSION}" \
    && playwright install --with-deps chromium \
    # @playwright/mcp may pin a different Playwright build; install its browser too.
    && find "$(npm root -g)/@playwright/mcp" -path '*/node_modules/playwright/cli.js' \
        -exec node {} install chromium \; \
    && chmod -R a+rwX /ms-playwright \
    && rm -rf /var/lib/apt/lists/* /root/.npm \
    && opencode --version && playwright --version

# ── Pre-baked WordPress, test library, and disciple-tools-theme ────────────────
COPY factory/bootstrap/ /opt/factory/bootstrap/
# Optional BuildKit secret avoids GitHub API rate limits: --secret id=github_token,env=GITHUB_TOKEN
RUN --mount=type=secret,id=github_token,env=GITHUB_TOKEN \
    WP_VERSION="${WP_VERSION}" DT_THEME_REPO="${DT_THEME_REPO}" DT_THEME_REF="${DT_THEME_REF}" \
    bash /opt/factory/bootstrap/install-wp.sh

# ── Factory scripts, instructions, and skills ──────────────────────────────────
COPY factory/ /opt/factory/
RUN chmod +x /opt/factory/run.sh /opt/factory/scripts/*.sh \
    && ln -s /opt/factory/scripts/verify.sh /usr/local/bin/factory-verify \
    && mkdir -p /var/www/html /workspace \
    && chmod -R a+rwX /opt/factory /var/www/html /workspace \
    # Actions mounts the workspace with a different owner than the container user.
    && git config --system --add safe.directory '*'

WORKDIR /workspace
# No ENTRYPOINT: Actions `container:` jobs override it; `docker run <image>` runs a full issue.
CMD ["/opt/factory/run.sh"]
