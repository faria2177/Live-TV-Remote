# Release key ও Auto Update

## কীভাবে কাজ করে
1. `main`-এ push হলে GitHub Actions APK বানায়। APK-তে সবসময় একই স্থায়ী release key দিয়ে সাইন করা হয়।
2. প্রতিটা build আগেরটার চেয়ে বড় `versionCode` পায়। এটা commit-এর সময় থেকে হিসাব হয়: `1000000 + 2026-01-01 থেকে কত মিনিট গেছে`। আর `versionName` নেওয়া হয় `pubspec.yaml` থেকে।
3. Workflow তারপর একটা GitHub Release (`v1.1.9-<code>`) বানায়। তাতে দুটো ফাইল থাকে: `Live-TV-Remote.apk` আর `version.json`।
4. TV-তে অ্যাপ চালু করলে প্রায় ২৫ সেকেন্ড পর এটা `releases/latest/download/version.json` দেখে নেয়। অ্যাপ চালু থাকলে প্রতি ৬ ঘণ্টা পরপর আবার দেখে। নতুন build পেলে "Update now" দেখায়। চাপলে APK ডাউনলোড হয় আর Android installer খোলে।
5. Settings-এ **Check for app update** বাটন দিয়ে নিজে থেকেও চেক করা যায়।

## GitHub Secrets (একবার সেট করতে হবে)
Repo → Settings → Secrets and variables → Actions → New repository secret

| নাম | মান |
|---|---|
| `RELEASE_KEYSTORE_BASE64` | keystore ফাইলের base64 টেক্সট |
| `RELEASE_KEYSTORE_PASSWORD` | keystore-এর password (store ও key দুটোর জন্য একই) |

Key alias হলো `livetv`। Secret না থাকলে APK debug key দিয়ে সাইন হয়, আর কোনো Release প্রকাশ হয় না।

> Keystore আর password হারাবেন না। এগুলো হারালে TV-তে থাকা অ্যাপ আর কখনো আপডেট হবে না। তখন অ্যাপ uninstall করে আবার install করতে হবে।

## প্রথমবার
আগের APK-গুলো সাইন হয়েছিল এলোমেলো debug key দিয়ে। তাই release key-এর প্রথম APK বসানোর আগে TV থেকে পুরনো অ্যাপটা **একবার uninstall** করতে হবে। এরপর থেকে সব আপডেট নিজে নিজেই হবে।

TV-তে প্রথম আপডেটের সময় "Install unknown apps" অনুমতি চাইতে পারে। **Allow install** চাপুন, অনুমতি চালু করুন, তারপর Back চাপুন।

## লোকাল build (ঐচ্ছিক)
`android/key.properties` (git-ignored):
```
storeFile=/path/to/live-tv-remote-release.jks
storePassword=...
keyPassword=...
keyAlias=livetv
```
