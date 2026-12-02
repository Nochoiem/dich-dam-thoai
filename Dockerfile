# Bản web Dịch Đàm Thoại: build server Rust rồi chép vào image Debian gọn nhẹ.
FROM rust:1-bookworm AS build
WORKDIR /src
COPY core core
COPY server server
RUN cd server && cargo build --release

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/server/target/release/dich-web /usr/local/bin/dich-web
ENV PORT=8090 DATA_DIR=/data
VOLUME /data
EXPOSE 8090
HEALTHCHECK --interval=60s --timeout=5s CMD curl -fs http://127.0.0.1:8090/healthz || exit 1
CMD ["dich-web"]
