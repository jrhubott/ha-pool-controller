#!/command/with-contenv bashio
# =============================================================================
# init-njspc.sh
# Runs once at container startup (s6 oneshot service).
# Reads HA add-on options, initialises config files in /data/, and patches
# the user-configured values (serial port, log level) into njspc's config.json.
# =============================================================================

bashio::log.info "Initialising nodejs-poolController..."

# ---------------------------------------------------------------------------
# Ensure directories exist
# /share/pool-controller/ is mounted from the HA /share directory — accessible
# via the HA file editor. Used for config.json files users may want to edit.
# /data is private add-on storage — used for logs, backups, runtime data.
# ---------------------------------------------------------------------------
mkdir -p /share/pool-controller/njspc/data /share/pool-controller/dashpanel
mkdir -p /data/njspc/logs /data/njspc/backups
mkdir -p /data/dashpanel/logs /data/dashpanel/backups /data/dashpanel/outQueues

# ---------------------------------------------------------------------------
# Read add-on options
# ---------------------------------------------------------------------------
SERIAL_PORT=$(bashio::config 'serial_port')
LOG_LEVEL=$(bashio::config 'log_level')
MQTT_ENABLED=$(bashio::config 'mqtt_enabled')
MQTT_HOST=$(bashio::config 'mqtt_host')
MQTT_PORT=$(bashio::config 'mqtt_port')
MQTT_USERNAME=$(bashio::config 'mqtt_username')
MQTT_PASSWORD=$(bashio::config 'mqtt_password')
MIRROR_ENABLED=$(bashio::config 'mirror_enabled')
MIRROR_ALLOWED_IP=$(bashio::config 'mirror_allowed_ip')
MIRROR_WRITABLE=$(bashio::config 'mirror_writable')
bashio::log.info "Serial port:  ${SERIAL_PORT}"
bashio::log.info "Log level:    ${LOG_LEVEL}"
bashio::log.info "MQTT enabled: ${MQTT_ENABLED}"

# ---------------------------------------------------------------------------
# njspc: config stored in /share/pool-controller/njspc/ (visible in HA file editor)
# ---------------------------------------------------------------------------
# Migrate poolConfig.json from private /data/ to /share/ (one-time, v1.0.14 -> v1.0.15)
if [ -f /data/njspc/data/poolConfig.json ] && [ ! -f /share/pool-controller/njspc/data/poolConfig.json ]; then
    bashio::log.info "Migrating poolConfig.json to /share/pool-controller/njspc/data/"
    mv /data/njspc/data/poolConfig.json /share/pool-controller/njspc/data/poolConfig.json
fi

if [ ! -f /share/pool-controller/njspc/config.json ]; then
    bashio::log.info "Creating default njspc config in /share/pool-controller/njspc/config.json"
    cp /app/njspc/defaultConfig.json /share/pool-controller/njspc/config.json
fi

# Patch serial port into config (always, to catch UI config changes)
if [ -n "${SERIAL_PORT}" ]; then
    tmp=$(mktemp)
    jq --arg port "${SERIAL_PORT}" \
        '.controller.comms.rs485Port = $port' \
        /share/pool-controller/njspc/config.json > "${tmp}" && mv "${tmp}" /share/pool-controller/njspc/config.json
    bashio::log.info "Set njspc serial port to ${SERIAL_PORT}"
fi

# ---------------------------------------------------------------------------
# RS-485 mirror (optional)
# On: ser2net owns the serial port. Its "bus" connection serves njspc on
# 127.0.0.1:9800 (read and write); its "mirror" connection relays the same
# traffic on port 9801 to one remote reader and drops anything the reader
# sends (no-acc-to-con), so the reader can never transmit on the bus.
# Off: njspc opens the serial port directly, as before. Both branches set the
# port fields every start, so turning the option off restores direct serial.
# Relay mode (mirror_writable): this add-on's njspc and dashPanel don't run
# (their run scripts check the option) and the mirror passes the remote
# controller's writes to the bus, so exactly one controller transmits. A
# writable port must be limited to one host, so it needs an allowed IP.
# ---------------------------------------------------------------------------
mkdir -p /data/ser2net
if [ "${MIRROR_WRITABLE}" = "true" ]; then
    if [ "${MIRROR_ENABLED}" != "true" ]; then
        bashio::exit.nok "Relay mode needs Mirror RS-485 on"
    fi
    if [ -z "${MIRROR_ALLOWED_IP}" ]; then
        bashio::exit.nok "Relay mode needs Mirror Allowed IP: a writable bus port is never open to any host"
    fi
fi
if [ "${MIRROR_ENABLED}" = "true" ]; then
    if [ -z "${SERIAL_PORT}" ]; then
        bashio::exit.nok "The mirror needs a serial port"
    fi
    if [ -n "${MIRROR_ALLOWED_IP}" ]; then
        if ! [[ "${MIRROR_ALLOWED_IP}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
            bashio::exit.nok "Mirror allowed IP must be an IPv4 address: ${MIRROR_ALLOWED_IP}"
        fi
        MIRROR_REMADDR="    remaddr: ${MIRROR_ALLOWED_IP},0"
    else
        MIRROR_REMADDR=""
        bashio::log.warning "Mirror allowed IP is empty: any host that can reach port 9801 can read the bus"
    fi
    if [ "${MIRROR_WRITABLE}" = "true" ]; then
        MIRROR_DROP_WRITES=""
    else
        MIRROR_DROP_WRITES="    no-acc-to-con: true"
    fi
    cat > /data/ser2net/ser2net.yaml <<EOF
%YAML 1.1
---
# Written by init-njspc.sh at every start; edits are overwritten.
connection: &bus
  accepter: tcp,127.0.0.1,9800
  connector: serialdev,${SERIAL_PORT},9600n81,local
  options:
    # njspc, the mirror relay, and one spare for a reconnect that
    # arrives before the old session is torn down
    max-connections: 3

connection: &mirror
  accepter: tcp,9801
  connector: tcp,127.0.0.1,9800
  # Drop a reader that goes quiet or stops draining its TCP queue
  # (timeout-on-os-queue), so it can't flow-control the bus connection.
  timeout: 30
  options:
    max-connections: 1
    kickolduser: true
${MIRROR_DROP_WRITES}
    timeout-on-os-queue: true
${MIRROR_REMADDR}
EOF
    tmp=$(mktemp)
    jq '.controller.comms.type = "netConnect"
      | .controller.comms.netConnect = true
      | .controller.comms.netHost = "127.0.0.1"
      | .controller.comms.netPort = 9800' \
        /share/pool-controller/njspc/config.json > "${tmp}" && mv "${tmp}" /share/pool-controller/njspc/config.json
    if [ "${MIRROR_WRITABLE}" = "true" ]; then
        bashio::log.warning "Relay mode on: this add-on's njspc and dashPanel stay stopped; ${MIRROR_ALLOWED_IP} controls the bus through port 9801"
    else
        bashio::log.info "RS-485 mirror on: njspc uses ser2net on 127.0.0.1:9800; mirror on port 9801 (allowed: ${MIRROR_ALLOWED_IP:-any})"
    fi
else
    rm -f /data/ser2net/ser2net.yaml
    # Undo only what the mirror set, so other port types (ScreenLogic, a
    # user's own network connection) are left alone.
    tmp=$(mktemp)
    jq 'if .controller.comms.netConnect == true
          and .controller.comms.netHost == "127.0.0.1"
          and .controller.comms.netPort == 9800
        then .controller.comms.type = "local" | .controller.comms.netConnect = false
        else . end' \
        /share/pool-controller/njspc/config.json > "${tmp}" && mv "${tmp}" /share/pool-controller/njspc/config.json
    bashio::log.info "RS-485 mirror off: njspc uses its own port settings (${SERIAL_PORT})"
fi

# Patch log level into config
if [ -n "${LOG_LEVEL}" ]; then
    tmp=$(mktemp)
    jq --arg level "${LOG_LEVEL}" \
        'if (.log.app | type) == "string" then .log.app = {enabled: true, level: $level, captureForReplay: false, logToFile: false} else .log.app.level = $level end' \
        /share/pool-controller/njspc/config.json > "${tmp}" && mv "${tmp}" /share/pool-controller/njspc/config.json
    bashio::log.info "Set njspc log level to ${LOG_LEVEL}"
fi

# Ensure the web server binds on all interfaces at port 4200
tmp=$(mktemp)
jq '.web.servers.http.ip = "0.0.0.0" | .web.servers.http.port = 4200' \
    /share/pool-controller/njspc/config.json > "${tmp}" && mv "${tmp}" /share/pool-controller/njspc/config.json

# ---------------------------------------------------------------------------
# MQTT configuration
# njspc reads interfaces from web.interfaces.<key> where the entry has
# type="mqtt", a fileName pointing to the bindings file, and options for
# the broker connection.  A top-level "mqtt" key is never read by njspc.
# ---------------------------------------------------------------------------
tmp=$(mktemp)
jq --argjson enabled "${MQTT_ENABLED}" \
    --arg host "${MQTT_HOST}" \
    --argjson port "${MQTT_PORT}" \
    --arg username "${MQTT_USERNAME}" \
    --arg password "${MQTT_PASSWORD}" \
    '.web.interfaces.mqtt.enabled = $enabled
   | .web.interfaces.mqtt.type = "mqtt"
   | .web.interfaces.mqtt.name = "MQTT"
   | .web.interfaces.mqtt.fileName = "mqtt.json"
   | .web.interfaces.mqtt.options.host = $host
   | .web.interfaces.mqtt.options.port = $port
   | .web.interfaces.mqtt.options.username = $username
   | .web.interfaces.mqtt.options.password = $password' \
    /share/pool-controller/njspc/config.json > "${tmp}" && mv "${tmp}" /share/pool-controller/njspc/config.json
bashio::log.info "MQTT config applied (web.interfaces.mqtt)"

# Symlink config and runtime dirs into the app directory
ln -sf /share/pool-controller/njspc/config.json /app/njspc/config.json
rm -rf /app/njspc/data && ln -sf /share/pool-controller/njspc/data /app/njspc/data
rm -rf /app/njspc/logs && ln -sf /data/njspc/logs /app/njspc/logs
rm -rf /app/njspc/backups && ln -sf /data/njspc/backups /app/njspc/backups

# ---------------------------------------------------------------------------
# dashPanel: config stored in /share/pool-controller/dashpanel/ (visible in HA file editor)
# ---------------------------------------------------------------------------
if [ -f /app/dashpanel/defaultConfig.json ] && [ ! -f /share/pool-controller/dashpanel/config.json ]; then
    bashio::log.info "Creating default dashPanel config in /share/pool-controller/dashpanel/config.json"
    cp /app/dashpanel/defaultConfig.json /share/pool-controller/dashpanel/config.json
fi

if [ -f /share/pool-controller/dashpanel/config.json ]; then
    # Enforce correct controller connection settings on every start.
    # The controller hostname is the add-on's Docker hostname (e.g. 71a43e53-pool-controller),
    # which is unique per HA installation — read dynamically via $(hostname).
    # useProxy=true routes the connection through the dashPanel server rather than
    # the browser, which is required behind HA ingress.
    ADDON_HOSTNAME=$(hostname)
    bashio::log.info "Setting dashPanel controller host to ${ADDON_HOSTNAME}:4200"
    tmp=$(mktemp)
    jq --arg host "${ADDON_HOSTNAME}" \
        '.web.services.useProxy = true
       | .web.services.protocol = "http://"
       | .web.services.ip = $host
       | .web.services.port = 4200' \
        /share/pool-controller/dashpanel/config.json > "${tmp}" && mv "${tmp}" /share/pool-controller/dashpanel/config.json
    ln -sf /share/pool-controller/dashpanel/config.json /app/dashpanel/config.json
fi

rm -rf /app/dashpanel/logs && ln -sf /data/dashpanel/logs /app/dashpanel/logs

# dashPanel looks for outQueues under its data/ subdirectory
mkdir -p /app/dashpanel/data
ln -sf /data/dashpanel/outQueues /app/dashpanel/data/outQueues

bashio::log.info "Initialisation complete."
