# দ্বিতীয় server: IPTVIDN (iptvidn.com)

**চালু করবেন যেভাবে:** Settings → **Use IPTVIDN server (BDIX)**। অ্যাপ এই পছন্দটা মনে রাখে, পরের বার চালু করলেও IPTVIDN-ই খুলবে। আবার GitHub-এর চ্যানেলে ফিরতে চাইলে Settings → **Use supplied GitHub channels.json** চাপুন।

## কীভাবে কাজ করে
- **চ্যানেল তালিকা:** হোমপেজের `div.item` থেকে নেওয়া হয়। গাইডে প্রতিটা চ্যানেল তার ক্যাটাগরির নিচে দেখায়, যেমন `IPTVIDN • Live Sports`, `IPTVIDN • News`। একই চ্যানেল কয়েকটা ক্যাটাগরিতে থাকলে তালিকায় একবারই আসে (`lib/services/iptvidn.dart`)।
- **Stream খোঁজা:** চ্যানেল চালালে আগে `play.php?stream=X` পেজের HTML থেকে `.m3u8` খোঁজে, দরকার হলে ভেতরের ২ স্তর পর্যন্ত iframe-ও দেখে। সেখানে না পেলে লুকানো WebView-এ পেজটা খুলে প্রথম `.m3u8` request ধরে (`IptvIdnResolver.kt`)। পাওয়া লিংক ১০ মিনিট cache-এ থাকে।
- **চালানো:** `Referer: http://iptvidn.com/` আর browser-এর User-Agent পাঠিয়ে চালানো হয়।
- **শুধু শব্দ, ছবি নেই:** এমন হলে master playlist-এর প্রথম variant দিয়ে আরেকবার চালায়।

## সীমাবদ্ধতা
- iptvidn.com শুধু BDIX/ISP নেটওয়ার্কের ভেতরে খোলে।
- অ্যাপ Flutter-এর `video_player` দিয়ে চলে। তাই MBox Pro-র `LiveFriendlyMediaSourceFactory` (non-IDR keyframe flag) এখানে বসানো যায় না, শুধু variant দিয়ে আবার চালানোর ব্যবস্থাটা আছে।
- সাইটের HTML বদলে গেলে `IptvIdn.parseHome()`-এর regex বদলাতে হতে পারে।
