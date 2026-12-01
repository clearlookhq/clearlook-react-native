// Expo config plugin: "plugins": [["@clearlookhq/react-native", { "key": "pk_live_..." }]]
// The native SDKs need no manifest or Info.plist changes (no permissions beyond INTERNET, which
// every Expo app has, and no tracking prompt), so the plugin only checks the key early: a typo
// shows at prebuild time instead of as silence later. Clearlook.init('pk_live_...') starts it.
module.exports = function withClearlook(config, props = {}) {
  const key = props.key
  if (key && !/^pk_(live|test)_[A-Za-z0-9]{8,}$/.test(key)) {
    throw new Error('@clearlookhq/react-native: "key" should look like pk_live_... (the project key from the App page)')
  }
  return config
}
