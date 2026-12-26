FROM nodered/node-red:latest-debian

# node-red-contrib-modbus uses udevadm for its serial-port picker.
# The upstream Node-RED image omits it, so the editor's search request fails.
USER root
RUN apt-get update \
    && apt-get install -y --no-install-recommends udev \
    && rm -rf /var/lib/apt/lists/*

USER node-red
