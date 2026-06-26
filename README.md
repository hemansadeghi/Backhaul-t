# Backhaul Tunnel Manager

اسکریپت منوی تعاملی برای تانل Backhaul بین ایران و خارج.

پروتکل‌ها: `TCP` · `TCPMUX` · `WSMUX` · `WSSMUX`

---

## کدوم مدل بزنیم؟

```
WSSMUX (گزینه ۴) + Preset (گزینه ۱)  ← همین
------------------------------------------------
امنیت + سرعت = بهترین بالانس
```

اگه سرعت محض میخوای و امنیت مهم نیست → `TCP`  
اگه CDN داری و TLS نمیخوای → `WSMUX`

---

## نصب (یک دستور)

همین رو بزن روی **هر دو سرور (ایران و خارج)**:

```bash
bash <(curl -s https://raw.githubusercontent.com/hemansadeghi/Backhaul-t/main/tunnel.sh)
```

بعد از اجرا:
1. نقش رو انتخاب کن (۱=ایران / ۲=خارج)
2. بزن **۷ (Install Binary)** → **۱ (GitHub)** → صبر کن نصب بشه
3. بدون خروج، برو **۱ (Create New Tunnel)**

### ایران
- پروتکل: **۴ (WSSMUX)**
- پورت: Enter (پیشفرض 9743)
- پورت فوروارد:
  ```
  443=127.0.0.1:443
  8443=127.0.0.1:8443
  (خط خالی = تمام)
  ```
- Tuning: **۱ (Preset)**
- یادداشت کن: `IP`, `Port`, `Token`

### خارج
- پروتکل: **۴ (WSSMUX)**
- پورت: همون ایران
- Iran IP: آیپی ایران
- Token: همون توکن
- Tuning: **۱ (Preset)**

✅ تموم.

---

## Uninstall

```bash
# از توی منو: گزینه ۹
# یا از خط فرمان:
bash tunnel.sh --uninstall
```

همه چیز پاک میشه (باینری، کانفیگ، سرویس‌ها).

---

## منوها

| گزینه | کار |
|-------|-----|
| ۱ | تانل جدید |
| ۲ | مدیریت تانل (Start/Stop/Restart/Logs/Edit/Delete) |
| ۳ | بکاپ و بازیابی |
| ۴ | باز کردن پورت فایروال |
| ۵ | ارسال کانفیگ با SSH به سرور مقابل |
| ۶ | اطلاعات سیستم |
| ۷ | نصب/آپدیت باینری |
| ۸ | مانیتور لحظه‌ای |
| ۹ | حذف کامل |
| ۰ | خروج |

---

## Troubleshooting

| مشکل | راه‌حل |
|------|--------|
| `connection refused` | فایروال بسته هست. منوی ۴ رو بزن |
| `port already in use` | پورت اشغاله. عدد دیگه بزن |
| `token mismatch` | توکن دو سرور فرق داره |
| `TLS handshake failed` | گواهی خرابه. از منوی ۲ → Edit Config چک کن |

```bash
journalctl -u backhaul-iran-wssmux-9743 -n 30 --no-pager
systemctl status backhaul-iran-wssmux-9743
```

---

## ساختار فایل‌ها

```
/etc/backhaul/           ← کانفیگ‌ها و سرتیفیکیت
/etc/systemd/system/     ← سرویس‌ها
/usr/local/bin/backhaul  ← باینری
```
