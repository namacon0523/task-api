# ---------- ① ビルド用の段階：React と TypeScript を、ブラウザーで動くファイルに変える ----------
FROM public.ecr.aws/docker/library/node:24-alpine AS build
WORKDIR /app

COPY package.json package-lock.json ./
RUN npm ci

COPY tsconfig.json vite.config.ts index.html ./
COPY src ./src
RUN npm run build

# ---------- ② 実行用の段階：nginx で、できたファイルを配るだけ ----------
# root で動かない nginx（OpenShift の「ランダムな利用者番号」でも動く）
FROM public.ecr.aws/nginx/nginx-unprivileged:1.30-alpine

# OS の部品を最新にする（イメージスキャンで見つかる弱点を減らす）
USER root
RUN apk upgrade --no-cache
USER 101

# API の場所（compose や OpenShift で変えられる）
ENV API_URL=http://task-api:3100

COPY nginx/default.conf.template /etc/nginx/templates/default.conf.template
COPY --from=build /app/dist /usr/share/nginx/html

EXPOSE 8080
