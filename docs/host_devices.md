# Host device routing (round 55)

There is one WebSocket listener, browser listener, mDNS name and pairing store.
Only the main host process owns USB MIDI and native audio capture. Each physical
device has an independent runtime: controller, transport, volume filter, polling
clock/requests and analyzer. Auxiliary processes render device windows through
private loopback credentials; they never open USB MIDI or network listeners.

New clients send both `deviceSwitchVersion: 1` (round 54 state resets) and
`deviceSelectionVersion: 1` in authentication. The authenticated response adds
`devices: [{id, label, connected}]`, `selectedDevice` and `deviceConnected`.
IDs are opaque hashes of stable MIDI identities; display labels use only the last
two serial digits. A client without a selection always starts on the primary
(first) device, including round 54 clients that understand only state resets.

An optional `targetDevice` in authentication restores a client/window route.
`targetProof` must equal `hostMac(pairingKey, ['device', ...authContext, targetId])`.
The paired identity/key remains the same for every device.

Authenticated, encrypted `select_device: {targetDevice}` switches only its sender.
The host releases the old volume lease and analyzer subscription, sends
`device_changing`, opens the selected device and sends `device_changed` with a
fresh `deviceEpoch`, `deviceName` and `selectedDevice`. Writes carrying an old
epoch are discarded. `devices` messages announce additions and presence changes.

In multi-device operation a new client receives `device_missing` after USB loss.
Its host session/pairing stays alive, writes stop, analyzer/controller state clears,
and the selector remains usable. Discovery retries only the pinned transport and
sends `device_changed` after reopening it. Legacy clients retain `usb_missing`
and the established reconnect handshake. Single-device USB-loss behavior stays
unchanged.

Device windows use `--window=device --device=<opaque-id>`. Credentials travel only
through the private instance RPC, never through argv. Geometry and view settings
are namespaced by device; the main process owns their disk writes. The initial
window stays on the primary device; tray actions open/focus one window per device.

Native macOS/Windows capture uses one channel/engine per device. Audio selection
matches reported USB serials (Windows also resolves the physical USB container)
or a unique matching model. Linux selects the matching PulseAudio/PipeWire source.
Ambiguous audio routes fail instead of returning another device's meters.
