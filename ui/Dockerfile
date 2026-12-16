# NMBGMR DSpace UI: upstream dspace-angular at a release tag, plus the nmbgmr theme (theme/)
# and the settings in config/config.yml. Same build as upstream's Dockerfile.dist.
#
# Build context is this directory (ui/). Cloud Build runs it through scripts/build_ui_image.sh;
# to try it locally:  docker build -t dspace-angular-nmbgmr ui/

# Keep in step with the backend: the UI release must match the REST API's major version.
ARG DSPACE_ANGULAR_VERSION=dspace-10.1

# Step 1 - upstream source with the theme added
FROM docker.io/node:22-alpine AS build
ARG DSPACE_ANGULAR_VERSION

# python3, make, g++: some node modules compile native code on install
RUN apk --no-cache add python3 make g++

WORKDIR /app
ADD https://github.com/DSpace/dspace-angular/archive/refs/tags/${DSPACE_ANGULAR_VERSION}.tar.gz /tmp/dspace-angular.tar.gz
RUN tar -xzf /tmp/dspace-angular.tar.gz --strip-components=1 && rm /tmp/dspace-angular.tar.gz

# Dependencies first, so this layer is reused while only the theme changes
RUN npm ci --no-audit --no-fund

# Upstream lists themes by hand in angular.json and two component lists: register ours there
COPY build/register-theme.mjs /tmp/register-theme.mjs
COPY theme/ src/themes/nmbgmr/
RUN node /tmp/register-theme.mjs nmbgmr
# The theme's wording (theme/assets/i18n) over upstream's labels
RUN npm run merge-i18n -- -s src/themes/nmbgmr/assets/i18n

# The production build needs about 4 GB of memory
ENV NODE_OPTIONS="--max_old_space_size=4096"
RUN npm run build:prod

# Step 2 - server-side rendering runtime
FROM docker.io/node:22-alpine

WORKDIR /app
COPY --chown=node:node --from=build /app/dist /app/dist
COPY --chown=node:node --from=build /app/config /app/config
COPY --chown=node:node config/config.yml /app/config/config.yml

USER node
ENV NODE_ENV=production
EXPOSE 4000

# One Node process (envs/prod/app runs the same command): upstream's PM2 starts one worker
# per node CPU, which doesn't fit the pod's memory.
CMD ["node", "dist/server/main.js"]
