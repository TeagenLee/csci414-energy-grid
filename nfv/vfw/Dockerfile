FROM ubuntu:24.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      iproute2 nftables tcpdump \
    && rm -rf /var/lib/apt/lists/*
COPY start.sh vfw.nft /vfw/
RUN chmod +x /vfw/start.sh
CMD ["/vfw/start.sh"]
