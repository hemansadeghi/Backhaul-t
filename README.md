# 🚇 Backhaul Tunnel Manager

**مدیریت تانل‌های Backhaul بین سرور ایران و خارج — منوی تعاملی + Preset بهینه**

> نسخه: 1.1.1 | پروتکل‌ها: `TCP` · `TCPMUX` · `WSMUX` · `WSSMUX`

---

## ✅ کدوم مدل بزنیم؟ (امنیت + سرعت بالا)

```
🏆 WSSMUX + Preset  ← اینو بزن
─────────────────────────────
رمزنگاری TLS        ✅
مالتی‌پلکس           ✅
عبور از CDN          ✅
سرعت                ⭐⭐⭐
امنیت               بالا
```

> **WSSMUX (گزینه ۴) + Preset (گزینه ۱)** = بهترین بالانس امنیت و سرعت.

اگه سرعت محض میخوای → **TCP** (گزینه ۱)  
اگه CDN داری و TLS نمیخوای → **WSMUX** (گزینه ۳)

| پروتکل | رمز | Mux | CDN | سرعت | امنیت |
|--------|-----|-----|-----|------|-------|
| **TCP** | ❌ | ❌ | ❌ | ⭐⭐⭐⭐⭐ | کم |
| **TCPMUX** | ❌ | ✅ | ❌ | ⭐⭐⭐⭐ | کم |
| **WSMUX** | ❌ | ✅ | ✅ | ⭐⭐⭐ | متوسط |
| **WSSMUX** ✅ | ✅ | ✅ | ✅ | ⭐⭐⭐ | **بالا** |

---

## 🚀 نصب — یک خط دستور (روی ایران و خارج)

> این دستور رو **روی هر دو سرور (ایران و خارج)** بزن:

```bash
bash <(curl -s https://raw.githubusercontent.com/hemansadeghi/Backhaul-t/main/tunnel.sh)
```

اسکریپت اجرا میشه. اول منو نقش رو انتخاب کن، بعد گزینه **۷ (Install Binary)** رو بزن تا باینری دانلود و نصب بشه.  
بعدش بدون خروج از اسکریپت، برو به **۱ (Create New Tunnel)**.

### روی سرور ایران

1. نقش → **۱ (IRAN)**
2. منو → **۱ (Create New Tunnel)**
3. پروتکل → **۴ (WSSMUX)**
4. پورت → Enter (پیشفرض `9743`)
5. پورت فوروارد:
   ```
   Mapping #1: 443=127.0.0.1:443
   Mapping #2: 8443=127.0.0.1:8443
   (خط خالی)
   ```
6. Tuning → **۱ (Preset)**
7. یادداشت کن: `IP`، `Port`، `Token`

### روی سرور خارج

1. نقش → **۲ (KHAREJ)**
2. منو → **۱ (Create New Tunnel)**
3. پروتکل → **۴ (WSSMUX)**
4. پورت → همون ایران (`9743`)
5. Iran IP → آیپی ایران
6. Token → همون توکن
7. Tuning → **۱ (Preset)**

✅ **تانل آماده است.**

---

## 🗑️ حذف کامل Backhaul

داخل اسکریپت:

- منوی اصلی → **۹ (Uninstall)**
- تایپ کن `UNINSTALL` → همه چیز پاک میشه (باینری، کانفیگ، سرویس‌ها، سرتیفیکیت)

یا از خط فرمان:

```bash
bash tunnel.sh --uninstall
```

---

## ساختار فایل‌ها

```
/etc/backhaul/
├── iran-wssmux-9743.toml
├── kharej-wssmux-9743.toml
├── certs/{wssmux.crt, wssmux.key}
└── backups/

/etc/systemd/system/backhaul-iran-wssmux-9743.service
/usr/local/bin/backhaul
```

---

## منوها

| گزینه | کار |
|-------|-----|
| **۱ Create Tunnel** | تانل جدید |
| **۲ Manage Tunnels** | Start/Stop/Restart/Logs/Edit/Delete |
| **۳ Backup & Restore** | بکاپ و بازیابی |
| **۴ Firewall Helper** | باز کردن پورت |
| **۵ Sync Config** | ارسال کانفیگ با SSH |
| **۶ System Info** | اطلاعات سیستم |
| **۷ Install Binary** | نصب/آپدیت باینری |
| **۸ Live Monitor** | مانیتور لحظه‌ای |
| **۹ Uninstall** | حذف کامل |
| **۰ Exit** | خروج |

---

## تنظیمات پیشرفته

### ایران (Server)

| پارامتر | پیشفرض | توضیح |
|---------|--------|--------|
| `keepalive_period` | ۷۵ | ثانیه |
| `nodelay` | true | |
| `heartbeat` | ۴۰ | ثانیه |
| `channel_size` | ۴۰۹۶ | |
| `mux_con` | ۸ | |
| `mux_framesize` | ۳۲۷۶۸ | ۳۲KB |
| `mux_recievebuffer` | ۴۱۹۴۳۰۴ | ۴MB |
| `mux_streambuffer` | ۶۵۵۳۶ | ۶۴KB |
| `mss` | ۱۳۶۰ | |
| `so_rcvbuf` | ۴۱۹۴۳۰۴ | ۴MB |
| `so_sndbuf` | ۴۱۹۴۳۰۴ | ۴MB |

### خارج (Client)

| پارامتر | پیشفرض | توضیح |
|---------|--------|--------|
| `connection_pool` | ۸ | |
| `keepalive_period` | ۷۵ | ثانیه |
| `dial_timeout` | ۱۰ | ثانیه |
| `retry_interval` | ۳ | ثانیه |
| `nodelay` | true | |
| `mss` | ۱۳۶۰ | |

---

## عیب‌یابی

```bash
journalctl -u backhaul-iran-wssmux-9743 -n 50 --no-pager
systemctl status backhaul-iran-wssmux-9743
```

| مشکل | راه‌حل |
|------|--------|
| `port already in use` | پورت اشغاله. پورت عوض کن |
| `connection refused` | فایروال رو با منوی ۴ باز کن |
| `token mismatch` | توکن دو سرور یکی نیست |
| `TLS handshake failed` | گواهی خرابه. از منوی ۲ → Edit Config چک کن |

---

## همگام‌سازی SSH

منوی **۵** → کانفیگ رو انتخاب کن → آیپی سرور مقابل رو بده  
اولین بار کلید عمومی رو توی سرور مقصد کپی کن:

```bash
mkdir -p ~/.ssh
echo "کلید_عمومی" >> ~/.ssh/authorized_keys
```

---

## لایسنس

MIT
