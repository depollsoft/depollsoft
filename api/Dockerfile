# syntax=docker/dockerfile:1

FROM node:24-bookworm-slim
WORKDIR /build
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY tsconfig.json tsconfig.build.json ./
COPY src ./src
RUN npm run build

FROM node:24-bookworm-slim
ENV NODE_ENV=production
WORKDIR /app
COPY ["package.json", "package-lock.json*", "./"]
RUN npm ci --omit=dev --no-audit --no-fund
COPY ./node_modules/geoip-lite/data ./node_modules/geoip-lite/data
COPY --from=0 /build/bin ./bin

CMD ["node", "bin/index.js"]