FROM ubuntu:noble-20250910

WORKDIR /installer

COPY linux/build.sh .
COPY docker/entrypoint.sh .

RUN apt-get update \
    && apt-get install -y --no-install-recommends xorriso \
    && apt-get purge -y --auto-remove \
    && rm -rf /var/lib/apt/lists/*

RUN chmod +x /installer/entrypoint.sh
ENTRYPOINT [ "/installer/entrypoint.sh" ]