# Uzak Bağlantı

AnyDesk benzeri uzak masaüstü: Windows ve Android, ekran paylaşımı, uzaktan kontrol, iki yönlü dosya transferi.

- `app/`: Flutter uygulaması (hem bağlanan hem bağlanılan taraf)
- `server/`: Node.js sinyal sunucusu. Cihazları eşleştirir; ekran ve dosyalar buradan geçmez.

## 1. Sunucuyu çalıştırın

```sh
cd server
npm install
npm start            # ws://<bilgisayar-ip>:8080
```

Aynı ağda denemek için bu yeterlidir. İnternet üzerinden kullanmak için:

- Sunucuyu bir VPS'e kurup önüne TLS koyun (ör. Caddy) ve `wss://` kullanın.
- Bazı ağlarda (mobil veri, kurumsal ağ) doğrudan bağlantı kurulamaz. Bunun için bir TURN sunucusu
  (coturn, `use-auth-secret`) gerekir: `TURN_URL=turn:alanadi:3478 TURN_SECRET=... npm start`
- `id.key` dosyasını saklayın; silinirse tüm cihazların ID'si değişir.

## 2. Uygulamayı derleyin

```sh
cd app
flutter build windows --release    # Windows üzerinde, Visual Studio "C++ ile masaüstü" gerekir
flutter build apk --release        # Android Studio / SDK gerekir
```

GitHub'a yüklerseniz `.github/workflows/build.yml` ikisini de sizin için derler (Actions → Artifacts).

## 3. Kullanım

1. İki cihazda da sağ üstteki ayardan sunucu adresini girin.
2. Bağlanılacak cihazdaki **ID** ve **parolayı** diğerine yazıp **Bağlan** deyin.
3. Bağlanılan cihazda **İzin ver**'e basın.

Android telefona uzaktan dokunabilmek için o telefonda
Ayarlar → Erişilebilirlik → **Uzak Bağlantı kontrolü** açılmalıdır (kapalıyken yalnızca ekran görülür).
Play Store dışından kurulan APK'da Android 13+ bu ayarı engellerse: Uygulama bilgisi → ⋮ → "Kısıtlı ayarlara izin ver".

Alınan dosyalar: Windows'ta `İndirilenler\UzakBaglanti`, Android'de `İndirilenler/UzakBaglanti`.

## Güvenlik

- Her bağlantı hem parola hem karşı tarafta elle onay ister; bağlıyken "Kes" düğmesi görünür.
- Parola sunucuya gönderilmez; kanıtı DTLS sertifikalarına bağlanır. 3 yanlış denemede parola yenilenir.
- Video, komutlar ve dosyalar WebRTC ile şifreli gider.
- Profesyonel bir güvenlik denetiminden geçmedi.

## Bu sürümün sınırları

- Gözetimsiz erişim (onaysız bağlanma) yok.
- Dosya transferi "gönder" şeklindedir; karşı tarafın klasörlerini gezme yok.
- Windows'ta yalnızca birincil ekran; yönetici pencereleri ve UAC ekranı kontrol edilemez.
- Pano paylaşımı ve ses yok.
- Android'de yazı yazma, odaktaki yazı alanının sonuna ekler; parola alanlarına yazamaz.
- Android paketi deneme (debug) anahtarıyla imzalanır; dağıtmadan önce kendi anahtarınızı ekleyin.
