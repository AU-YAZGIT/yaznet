<div align="center">

# yaznet

```text
  ___    ___  ________   ________   ________    _______   _________
 |\  \  /  /||\   __  \ |\_____  \ |\   ___  \ |\  ___ \ |\___   ___\
  \ \  \/  / /\ \  \|\  \ \|___/  /|\ \  \\ \  \\ \   __/|\|___ \  \_|
   \ \    / /  \ \   __  \    /  / / \ \  \\ \  \\ \  \_|/__   \ \  \
    \/  /  /    \ \  \ \  \  /  /_/__ \ \  \\ \  \\ \  \_|\ \   \ \  \
  __/  / /       \ \__\ \__\|\________\\ \__\\ \__\\ \_______\   \ \__\
 |\___/ /         \|__|\|__| \|_______| \|__| \|__| \|_______|    \|__|
 \|___|/                                                                
```

**Bu ağ YAZGIT Hackathon 2026 için hazır mı?**

GitHub, APT ve Cordatus servislerinin ağ üzerinden erişilebilirliğini kontrol eden hafif bir ağ hazırlık aracı.

[English](README.md) · [Türkçe](README.tr.md)

</div>

---

Kampüs ve etkinlik ağları, geliştiricilerin ihtiyaç duyduğu servisleri fark ettirmeden engelleyebilir: SSH, paket depoları veya UDP tabanlı bağlantılar. Bir portun açık olması, arkasındaki servisin gerçekten kullanılabildiği anlamına gelmez.

**yaznet gerçek protokol yanıtlarını kontrol eder**, neyin başarısız olduğunu açıklar ve bilinen bir alternatif varsa önerir.

- **Hafif:** Saf Bash, `curl` ve standart sistem araçlarıyla çalışır.
- **Root yetkisi gerektirmez:** Daemon, arka plan servisi veya telemetri yoktur.
- **Yapılandırılabilir:** Kontrol hedefleri düz metin bir yapılandırma dosyasında tutulur.
- **Gizliliğe duyarlı:** Hiçbir veri otomatik olarak yüklenmez.

## Hızlı başlangıç

### Kurulum

```bash
bash scripts/install.sh
```

Kurulum betiği yaznet'i `~/.local/share/yaznet` dizinine kopyalar ve `~/.local/bin/yaznet` konumunda bir komut bağlantısı oluşturur. `~/.local/bin` dizini `PATH` içinde değilse eklemeniz gereken satırı gösterir. Kabuk yapılandırma dosyalarınızı kendisi değiştirmez.

### Çalıştırma

```bash
yaznet
```

Kurulum yapmak istemiyorsanız depodan doğrudan çalıştırabilirsiniz:

```bash
bash run.sh
```

**Gereksinimler:** Bash 4.3 veya üzeri, `curl`, `getent` ve standart coreutils araçları. İsteğe bağlı kontroller için gerekli araçlar bulunamazsa ilgili kontrol açıklama mesajıyla atlanır. yaznet sizden paket kurmanızı istemez; test ettiğiniz şey zaten paket yöneticisi olabilir.

## yaznet neleri kontrol eder?

| Alan | Kontrol | Ne doğrulanır? |
|---|---|---|
| Git | GitHub HTTPS | Tam bir HTTPS isteği, HTTP durum kodu ve TLS sertifika sağlayıcısı |
| Git | GitHub SSH (22) | Gerçek bir `SSH-2.0-` sunucu başlığı |
| Git | GitHub SSH (443) | SSH'nin, port 22 engellendiğinde kullanılabilen `ssh.github.com:443` üzerinden çalışması |
| APT | Ubuntu deposu (80 / 443) | Deponun `Release` dosyasının indirilebilmesi |
| Cordatus | Ana web sitesi | Siteye HTTPS bağlantısı |
| Cordatus | STUN/TURN | UDP STUN binding isteğine yanıt alınması |
| Cordatus | Sunucu TCP 1035 | TCP bağlantısının kurulabilmesi |
| Cordatus | Model indirme | İndirme hızının ölçülmesi — **henüz uygulanmadı** |

Kontrol hedefleri [`config/targets.conf`](config/targets.conf) dosyasında tanımlanır.

## Örnek çıktı

Aşağıdaki çıktı örnek bir çalıştırmaya aittir. Makine adı, SSID, sertifika ayrıntıları ve özel IP adresleri gizlenmiştir.

```text
yaznet 0.1.0
  Targets:       ~/.local/share/yaznet/config/targets.conf
  Timeout:       5s per probe, 60s total

Environment
  OS:                Ubuntu
  OS version:        24.04
  WSL:               Yes (WSL2)
  Hostname:          my-laptop
  Interface:         eth0
  Local IP:          <private-ip>
  Default gateway:   <private-ip>
  DNS servers:       <private-ip>

Network
  SSID:              Example-WiFi
  WSL networking:    nat
  Fingerprint:       abcdef012345
  Gateway network:   <private-ip>/24
  Upstream DNS:      <private-ip>
  Local time:        2026-12-10 07:20 +0300

Git
  PASS  GitHub HTTPS               694 ms  HTTP 200
  PASS  GitHub SSH                 482 ms  banner: SSH-2.0-53fa68c0
  PASS  GitHub SSH (443)           374 ms  banner: SSH-2.0-53fa68c0

APT
  PASS  Ubuntu mirror 80          1159 ms  HTTP 200
  PASS  Ubuntu mirror 443          604 ms  HTTP 200

Cordatus
  PASS  Main site                  369 ms  HTTP 200
  PASS  STUN/TURN                   92 ms  STUN binding success
  PASS  Server TCP 1035             90 ms  connected
  SKIP  Model download                     no check implemented

Summary: 8 passed, 0 warnings, 0 failed, 1 skipped

Verdicts
  Git        OK         HTTPS works. SSH on port 22 works. SSH on port 443 works too.
  Apt        OK         Mirror reachable on port 80 and over HTTPS.
  Cordatus   INCOMPLETE All checks that ran passed. Model download was not checked.
```

`INCOMPLETE`, `FAIL` ile aynı anlama gelmez: çalıştırılan tüm kontroller başarılı olmuş olabilir, ancak kritik bir kontrol henüz uygulanmadığı veya çalıştırılamadığı için sonuç tamamlanmamıştır.

## Sonuçları anlama

### Kontrol durumları

| Durum | Anlamı |
|---|---|
| `PASS` | Kontrol başarılı oldu. |
| `WARN` | Kontrol çalışıyor ancak bir çekince var (örneğin bağlantı yavaş). |
| `FAIL` | Kontrol başarısız oldu. Kritik bir başarısızlık, programın `1` çıkış koduyla sonlanmasına neden olur. |
| `SKIP` | Kontrol çalıştırılmadı: henüz uygulanmamış, gerekli araç eksik veya zaman bütçesi yetersiz olabilir. |

### Hata neden kodları

Her başarısız kontrol, ağ kısıtlaması ile diğer sorunları ayırt etmeye yardımcı olan bir neden kodu içerir.

| Kod | Anlamı |
|---|---|
| `DNS_NXDOMAIN` / `DNS_TIMEOUT` | Alan adı bulunamadı veya DNS sunucusu zamanında yanıt vermedi. |
| `TCP_TIMEOUT` | Bağlantı zaman aşımına uğradı; paketler sessizce düşürülüyor olabilir. |
| `TCP_REFUSED` | Bağlantı etkin olarak reddedildi. |
| `TCP_ERROR` | Bağlantı başka bir nedenle başarısız oldu; ayrıntı mesajını kontrol edin. |
| `TLS_INTERCEPT` | Sertifika sağlayıcısı beklenenden farklı; proxy veya TLS incelemesi söz konusu olabilir. |
| `HTTP_4XX` / `HTTP_5XX` | Sunucu HTTP hatası döndürdü. Bu tek başına ağ engelini kanıtlamaz. |
| `BANNER_MISSING` | Port bağlantıyı kabul etti ancak sunucu beklenen başlığı göndermeden bağlantıyı kapattı. |
| `UDP_NO_REPLY` | Zamanında UDP yanıtı alınamadı; UDP filtreleniyor veya ilgili servisi dinleyen bir süreç bulunmuyor olabilir. |
| `SLOW` | Servis çalışıyor ancak yapılandırılmış hız eşiğinin altında. |
| `TOOL_MISSING` | Kontrolün ihtiyaç duyduğu araç kurulu değil. |
| `CONFIG_ERROR` | Hedef yapılandırma satırı kullanılamadı. |

### Kategori sonuçları

Kategori sonucu, o kategorideki kontrolleri genel bir değerlendirmede birleştirir. Mümkün olduğunda alternatif bir çözüm de sunar. Örneğin port 22 üzerinden SSH başarısız olurken port 443 üzerinden çalışıyorsa yaznet, `~/.ssh/config` dosyasına eklenebilecek yapılandırmayı gösterir.

| Sonuç | Anlamı |
|---|---|
| `OK` | Çalıştırılan tüm kontroller başarılı oldu. |
| `PARTIAL` | Bir kontrol başarısız olsa da çalışan bir alternatif var, yalnızca kritik olmayan kontroller başarısız oldu veya uyarılar alındı. |
| `FAIL` | Kritik bir kontrol başarısız oldu ve çalışan bir alternatif bulunamadı. |
| `INCOMPLETE` | Çalıştırılan tüm kontroller başarılı oldu ancak kritik bir kontrol çalıştırılamadı. |
| `UNKNOWN` | Hiçbir kontrol tamamlanamadı. |

yaznet, bir kontrolün kanıtlayabileceği şeyleri olduğundan güçlü göstermemeye dikkat eder. Tek başına başarısız bir bağlantı, sorunun güvenlik duvarından kaynaklandığını kanıtlamaz. Örneğin aynı servis alternatif bir porttan yanıt veriyorsa port filtrelemesine işaret edebilir.

## Kullanım

```bash
yaznet                       # Tüm kontrolleri çalıştır
yaznet check <category>      # Tek bir kategoriyi çalıştır (git, apt, cordatus, ...)
yaznet list                 # Kategorileri ve hedefleri listele
yaznet env                  # Ortam ve ağ bilgilerini göster
yaznet uninstall            # yaznet'i kaldır; kayıtlı sonuçları koru
yaznet --version
yaznet --help
```

### Komut satırı seçenekleri

| Seçenek | Açıklama |
|---|---|
| `--timeout N` | Her kontrol için izin verilen süre (varsayılan: `5` saniye). |
| `--targets FILE` | Belirli bir hedef dosyasını kullan. |
| `--json` | İnsan tarafından okunabilir rapor yerine tek bir JSON belgesi yazdır (`run` ve `check`). |
| `--no-color` / `--color` | Terminal renklerini kapat veya zorla aç. |
| `--quiet` | Yalnızca başarılı olmayan kontrolleri göster. |
| `--verbose` | Her kontrolün hedefini de göster. |
| `--skip-throughput` | İndirme hızı kontrolünü atla. |
| `--purge` | `uninstall` ile birlikte kullanıldığında kayıtlı sonuçları da sil. |

### Ortam değişkenleri

| Değişken | Açıklama |
|---|---|
| `YAZNET_TIMEOUT` | Her kontrol için varsayılan zaman aşımı (saniye). |
| `YAZNET_BUDGET` | Toplam çalıştırma süresi bütçesi (varsayılan: `60` saniye). Bütçe içinde başlayamayacak kontroller atlanır. |
| `YAZNET_BANNER` | Başlık gösterimi: `auto` (varsayılan; yalnızca terminalde), `always` veya `never`. |
| `NO_COLOR` | Renkli çıktıyı devre dışı bırakır. |

**Çıkış kodları**

- `0` — tüm kritik kontroller başarılı.
- `1` — en az bir kritik kontrol başarısız.
- `2` — kullanım veya dahili hata.

Bu çıkış kodları yaznet'in betiklerde ve otomatik kurulum kontrollerinde kullanılmasını sağlar.

## JSON çıktısı

`--json` seçeneği standart çıktıya tam olarak bir JSON belgesi yazar. İnsan tarafından okunabilir rapor gösterilmez; `--quiet` seçeneği JSON çıktısını değiştirmez.

```bash
yaznet --json > run.json
yaznet --json | python3 -m json.tool
yaznet check git --json
```

Kısaltılmış örnek:

```json
{
  "yaznet": "0.1.0",
  "generated": "2026-12-10T07:18:34+03:00",
  "scope": "all",
  "environment": {
    "os": "Ubuntu",
    "os_version": "24.04",
    "wsl": "2",
    "interface": "eth0"
  },
  "summary": {
    "pass": 8,
    "warn": 0,
    "fail": 0,
    "skip": 1,
    "critical_failed": 0
  },
  "records": [
    {
      "status": "PASS",
      "category": "git",
      "name": "GitHub HTTPS",
      "type": "http",
      "target": "https://github.com/",
      "critical": true,
      "detail": "HTTP 200",
      "reason": "",
      "hint": "",
      "elapsed_ms": 623
    }
  ],
  "verdicts": [
    {
      "category": "git",
      "status": "OK",
      "summary": "HTTPS works. SSH on port 22 works. SSH on port 443 works too.",
      "advice": []
    }
  ],
  "exit_code": 0
}
```

Bilinmeyen değerler `null` olarak gösterilir. JSON çıktısında makine adı, yerel IP, kullanıcı adı veya ham ağ geçidi ve DNS adresleri bulunmaz. Ancak ağ adı (SSID) yer alır. Ağ parmak izi, ağ geçidi alt ağı ve DNS sunucularından türetilen bir özettir. Amacı ağları gruplamaya yardımcı olmaktır; iki cihazın aynı fiziksel ağda olduğunun kanıtı değildir.

## Ağ kimliği

WSL üzerinde Linux içinden görülen ağ geçidi ve DNS adresleri, WSL'nin sanal ağına aittir. Bilgisayarın bağlı olduğu gerçek Wi-Fi ağını tanımlamaz.

Yanıltıcı ağ bilgisi raporlamamak için yaznet, gerçek varsayılan ağ geçidini, DNS sunucularını, bağlantı türünü ve bağlantı profilinin adını (genellikle SSID) öğrenmek üzere `powershell.exe` aracılığıyla Windows'a sorgu gönderir. Windows'a erişilemezse WSL'nin sanal değerlerini kullanmak yerine ağ adı ve parmak izi boş bırakılır.

Yerel Linux ortamında yaznet sistemin kendi ağ geçidi ve DNS bilgilerini kullanır. Bu yöntemle ağ adı alınamaz.

Parmak izi yalnızca gruplama amaçlı bir ipucudur: farklı ağlar aynı adres düzenini kullanabilir; büyük bir kampüs ağı da birden fazla alt ağ içerebilir.

## Hedefler ve yapılandırma

Kontrol hedefleri [`config/targets.conf`](config/targets.conf) dosyasında saklanır. Yorum satırı olmayan her satır şu biçimdedir:

```text
category | name | type | target | critical | hint
```

- **`type`** — `dns`, `tcp`, `http`, `ssh`, `stun` veya `throughput`. Bilinmeyen bir tür programın çökmesine neden olmaz; `SKIP` olarak raporlanır.
- **`critical`** — `yes` veya `no`. Yalnızca kritik kontrollerin başarısız olması çıkış kodunu `1` yapar.
- **`hint`** — önerilen alternatif çözüm; yoksa `-` kullanılır. Yalnızca kontrol başarısız olduğunda gösterilir.
- Boş satırlar ve `#` ile başlayan satırlar yok sayılır.
- `[meta]` bölümü Cordatus sunucu adresi gibi tekrar kullanılabilir değerleri tutar. İsim, hedef veya öneri alanındaki `${NAME}` ifadeleri bu bölümdeki değerlerle değiştirilir.

Tek bir çalıştırma için farklı bir dosya kullanabilirsiniz:

```bash
yaznet --targets ./my-targets.conf
```

`~/.config/yaznet/targets.conf` konumundaki kişisel yapılandırmanız yeniden kurulum sırasında korunur.

## Kurulum, güncelleme ve kaldırma

```bash
bash scripts/install.sh       # Kur veya yeniden kur
yaznet uninstall              # yaznet'i kaldır, kayıtlı sonuçları koru
yaznet uninstall --purge      # yaznet'i ve kayıtlı sonuçları kaldır
```

| Öğe | Konum |
|---|---|
| Uygulama dosyaları | `~/.local/share/yaznet/` |
| Komut | `~/.local/bin/yaznet` (symlink) |
| Kayıtlı sonuçlar | `~/.local/state/yaznet/` |
| Kişisel yapılandırma | `~/.config/yaznet/` |

Kurulum veya yeniden kurulum, kayıtlı sonuçların ya da kişisel yapılandırmanın üzerine yazmaz. Kurulum betiği çevrimdışı çalışır; dolayısıyla USB bellekten veya kaynak arşivinden kopyalamak yeterlidir.

Kaldırma işlemi yalnızca yaznet'e ait olduğu doğrulanabilen dosyaları siler. İşaretleyici dosyası bulunmayan bir dizin veya başka bir konumu gösteren symlink olduğu gibi bırakılır. Güncelleme yapmak için yeni sürümün içinden kurulum betiğini tekrar çalıştırın.

## Gizlilik

yaznet yalnızca yapılandırma dosyanızda tanımlı hedeflerle iletişim kurar. Sonuçları otomatik olarak yüklemez ve varsayılan olarak kaydetmez.

Şunlara dikkat edin:

- Terminal raporu makine adınızı ve yerel ağ adreslerinizi içerir. Herkese açık paylaşmadan önce bu bilgileri gizleyin.
- JSON çıktısı makine adını, yerel IP'yi, kullanıcı adını ve ham ağ geçidi/DNS adreslerini içermez.
- JSON çıktısı **ağ adını (SSID) içerir**.

## Geliştirme

Testler; açık bağlantıları, kapalı portları, sessizce düşürülen paketleri ve başlık göndermeden bağlantıyı kapatan sunucuları taklit etmek için yerel sahte sunucular kullanır. Harici ağ bağlantısı gerekmez. Test dinleyicileri için `python3` gerekir.

```bash
just test                 # Tüm testleri çalıştır
just test -v verdicts     # "verdicts" ile eşleşen testleri ayrıntılı çalıştır
just lint                 # bash -n; kuruluysa shellcheck
just check                # Lint + testler
just demo                 # Sahte verilerle örnek çıktı üret
```

`just` yalnızca isteğe bağlı bir kısayoldur. Test çalıştırıcısını doğrudan da kullanabilirsiniz:

```bash
bash tests/run_all.sh
bash tests/run_all.sh -v verdicts
```

`tests/test_*.sh` biçimindeki tüm dosyalar otomatik bulunur. Her test dosyası, başarısızlık durumunda sıfırdan farklı bir çıkış kodu döndürmelidir.

### Depo yapısı

```text
run.sh                  Giriş noktası (kurulumda `yaznet` komutu olur)
config/targets.conf     Kontrol hedefleri ve yapılandırma
scripts/                Ana mantık, çıktı, ortam, ağ kimliği,
                        kurulum betiği, sonuçlar ve protokol kontrolleri
tests/                  Modül testleri ve test çalıştırıcısı
docs/ARCHITECTURE.md    Mimari ve tasarım notları
results/                Geliştirme çalıştırmaları (git-ignored)
```

Uygulama ayrıntıları için kayıt biçimini, hata sınıflandırmasını ve sonuç kurallarını açıklayan [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) dosyasına bakın.

## Proje durumu

### Uygulandı

- DNS, TCP, HTTP (TLS sertifika sağlayıcısı dahil), SSH başlığı ve STUN kontrolleri
- Git ve APT kategori sonuçları
- Ortam ve ağ kimliği raporlaması
- JSON çıktısı
- Kurulum ve kaldırma

### Henüz uygulanmadı

- **İndirme hızı / model indirme:** Kontrol henüz yazılmadı ve indirme URL'si yapılandırılmadı (`targets.conf` içinde `THROUGHPUT_URL = URL_TBD`). Bu nedenle Cordatus model indirme kontrolü atlanır ve Cordatus sonucu `INCOMPLETE` olur.
- **`export`, `history` ve `update`:** Bu komutlar tasarımda yer alıyor ancak şu anda kullanılamadıklarını belirten mesaj gösteriyor.

---

<sub>Etkinlik başlamadan önce ağın hazır olup olmadığını bilmek isteyen geliştiriciler için geliştirildi.</sub>
