# Pool Controller Add-on

This add-on packages [nodejs-poolController](https://github.com/tagyoureit/nodejs-poolController)
and the [dashPanel UI](https://github.com/rstrouse/nodejs-poolController-dashPanel) into a single
Home Assistant add-on for controlling Pentair pool equipment (IntelliCenter, IntelliTouch,
EasyTouch, and others) over RS-485 serial.

## Prerequisites

- An RS-485 serial adapter connected to your Pentair pool controller (e.g., USB RS-485 dongle)
- The adapter must be visible to your Home Assistant host as a `/dev/tty*` device

## Configuration

### Serial Port

Select the RS-485 serial device connected to your pool equipment from the dropdown.
Common values:
- `/dev/ttyUSB0` — USB RS-485 adapter
- `/dev/ttyAMA0` — onboard UART (Raspberry Pi)

### Log Level

Controls the verbosity of the nodejs-poolController log output visible in the add-on logs tab:
- `error` — only errors
- `warn` — errors and warnings
- `info` — normal operation (default)
- `debug` — detailed debugging output
- `silly` — maximum verbosity (very verbose)

### MQTT

To publish pool state to an MQTT broker, enable MQTT and provide the broker connection details:

| Option | Description |
|--------|-------------|
| `mqtt_enabled` | Enable or disable MQTT publishing |
| `mqtt_host` | Broker hostname or IP address |
| `mqtt_port` | Broker port (default: 1883) |
| `mqtt_username` | Broker username (optional) |
| `mqtt_password` | Broker password (optional) |

### Network

Both the dashPanel UI and the njspc REST API are **not exposed** on the local network by default.
They are accessible through HA's ingress proxy (sidebar) without any port configuration.

To enable direct local network access, open the add-on's **Configuration** tab, go to **Network**,
and set the desired host port(s):

| Port | Purpose | Suggested host port |
|------|---------|-------------------|
| `4200/tcp` | njspc REST API / Socket.IO — for external integrations (MQTT, SmartThings, REST) | 4200 |
| `5150/tcp` | dashPanel UI — for direct browser access without HA ingress | 5150 |
| `9801/tcp` | RS-485 mirror — only with **Mirror RS-485** on (below); read-only unless **Relay mode** is on | 9801 |

Save and restart the add-on. Clear a field to disable that port again.

- API: `http://<ha-host>:4200`
- dashPanel: `http://<ha-host>:5150`

### RS-485 Mirror (testing a replacement controller)

Turn on **Mirror RS-485** to let one other nodejs-poolController (for example a
Raspberry Pi you plan to move the bus to) read every packet on the bus while this
add-on stays in control. Only one RS-485 adapter needs to be wired.

| Option | Description |
|--------|-------------|
| `mirror_enabled` | Off by default. When on, ser2net takes over the serial port |
| `mirror_allowed_ip` | IPv4 address of the one host allowed to connect to the mirror. Blank allows any host (not allowed in relay mode) |
| `mirror_writable` | **Relay mode**, off by default. Hands control of the bus to the remote controller (below) |

How it works:

- ser2net opens the serial port and serves it to this add-on's controller on
  `127.0.0.1:9800` (inside the container only), read and write as before.
- A second ser2net connection relays the same traffic on port `9801`. Anything the
  remote controller sends is **discarded**, so it can never transmit on the bus.
- If the remote reader stops reading, ser2net drops it after 30 seconds
  (`timeout-on-os-queue`), so it can't stall this add-on's connection.
- Map host port `9801/tcp` under **Network** to make the mirror reachable.

On the remote nodejs-poolController, set the RS-485 port to a network connection to
`<home-assistant-ip>:9801` (`controller.comms.type: "netConnect"`).

Turning the option off returns this add-on to opening the serial port directly.
ser2net's generated config is in `/data/ser2net/ser2net.yaml`.

#### Relay mode (handing control to the remote controller)

With **Relay mode** (`mirror_writable`) on, the remote controller on the mirror port
becomes the pool controller while the wires stay on this add-on's adapter:

- This add-on's nodejs-poolController and dashPanel don't start, so only one
  controller ever transmits on the bus. The **Pool** sidebar panel shows nothing.
- The mirror passes the remote controller's writes to the bus.
- It needs **Mirror RS-485** on and a **Mirror Allowed IP**; the add-on refuses to
  start otherwise, because port 9801 then controls your pool equipment. The link has
  no TLS: use it only on a network you trust, and only for as long as you need it.

Turn **Relay mode** off and restart the add-on to take control back.

## Accessing the UI

Once running, the dashPanel interface is accessible directly from the **Pool** entry in the
Home Assistant sidebar. The UI is served through HA's ingress proxy and does not require
any port configuration.

## First-time Setup

1. Start the add-on
2. Open the Pool panel from the HA sidebar
3. Follow the njspc first-run wizard to configure your pool equipment type and settings
4. All configuration is saved persistently and survives add-on restarts

## Persisted Data

Configuration files are stored in `/share/pool-controller/` and are accessible via the
Home Assistant file editor:

| File | Purpose |
|------|---------|
| `njspc/config.json` | njspc main configuration (serial port, MQTT, web server settings) |
| `njspc/data/poolConfig.json` | Pool equipment config (circuits, pumps, schedules, names) |
| `dashpanel/config.json` | dashPanel UI configuration |

Logs and backups are stored in private add-on storage (`/data/`) and persist across restarts.


