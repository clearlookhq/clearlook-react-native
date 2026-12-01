# Clearlook for React Native and Expo

Who uses your app, which screens they visit, where it crashes, and who taps to call or WhatsApp you,
on Android and iOS, next to your website, in [Clearlook](https://clearlook.dev).

```ts
import { Clearlook, useClearlookNavigation } from '@clearlookhq/react-native'
Clearlook.init('pk_live_...')
const nav = useNavigationContainerRef(); useClearlookNavigation(nav)
```

Expo: add `["@clearlookhq/react-native", { "key": "pk_live_..." }]` to `plugins` and make a development
build. Guide: [docs.clearlook.dev/react-native](https://docs.clearlook.dev/react-native).

## Privacy

No advertising ID, no device ID and no consent popup needed: a random install id that changes every
day, the day of install kept on the phone for retention, and the sender's address used only for the
country. Emails, phone numbers and card numbers in properties are masked before anything is stored.

MIT licensed.
