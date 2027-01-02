# Shitsuji

[English](README.md)

> Şirket içi toplantılar ve ücretli müşteri işleri dahil her türlü ticari kullanım için [@hcelalaydin’den önceden yazılı izin alman gerekir](https://github.com/hcelalaydin/shitsuji/issues/new).

Merhaba! Toplantı notlarım düzgün tutulsun ama verim de bilgisayarımdan çıkmasın istiyordum. Claude Fable çıktığında onunla yapmaya giriştiğim ilk büyük uygulama buydu, sandığımdan çok daha zormuş. Birkaç hafta uğraştım, gereksiz yere karmaşıklaştırdım ve bıraktım. Aylar sonra son bir kez daha başına oturdum, ortaya bu çıktı. Shitsuji (執事) Japoncada "kâhya" demek.

![Bütün kayıtlar; her toplantı bir kilim olarak çiziliyor](docs/shelf.png)

## Neler yapıyor

- Mikrofonunu ve bilgisayarın sesini ayrı ayrı kaydediyor, toplantı uygulamasına dokunmuyor. Görüşmeye bot girmiyor.
- Kaydı Mac'inde yazıya döküyor, kimin ne dediğini ayırıyor.
- Yapılacaklar ve kararlarla birlikte özet çıkarıyor. Bir maddenin üstüne gelince toplantının neresinden geldiğini gösteriyor.
- Toplantıları projelere ayırıyor, açık işleri tek yerde topluyor.
- Söylenen her şeyde arama yapıyor.
- Her toplantıyı bir kilim olarak çiziyor: her konuşmacı bir renk, her söz bir motif.

![Seçili bir iş ve dayandığı anlar](docs/meeting.png)

![Bir proje sayfası](docs/project.png)

![Toplantılarda arama](docs/search.png)

Her şey yerel modellerle çalışıyor. Modeli değiştirebilir, kendi modelini ekleyebilir, istersen Ollama, bulut modeli ya da AssemblyAI bağlayabilirsin. Uzaktaki seçeneklerden birini kendin seçmedikçe verin Mac'inden çıkmıyor.

![Model ayarları](docs/models.png)

![Dinleme ve özetin nerede çalışacağı](docs/engines.png)

## Kurulum

Apple Silicon işlemcili bir Mac ve macOS 26 gerekiyor. Uygulama İngilizce açılıyor; Türkçe için Settings → General → Language → App.

1. [Releases](../../releases) sayfasından `Shitsuji.dmg` dosyasını indir (11 MB).
2. Uygulamanın Apple onayı yok, o yüzden macOS ilk açılışta engelliyor. Sistem Ayarları → Gizlilik ve Güvenlik'ten **Yine de Aç**'a bas.
3. Ayarlar → Modeller'den bir dinleme modeli ve bir dil modeli indir. İkisi birlikte 8 GB bellekli Mac'te 3,6 GB, daha büyüklerinde 6,6 GB.

Hata yapabiliyor, önemli şeyleri kontrol et. Bir de kayıt aldığını karşındakilere söyle; birçok yerde onayları gerekiyor.

## Katkı

Şimdilik yalnızca kendi Mac'imde denedim; hata bildirimi ve PR'lara çok sevinirim 🙂

Xcode 26 gerekiyor:

```bash
scripts/app.sh    # build/Shitsuji.app
swift test --scratch-path .build/test -Xswiftc -O
```

Bir model çökerse kayıt etkilenmesin diye üç ayrı süreç var: `Shitsuji` (arayüz ve kayıt), `Ear` (yankı temizliği, [whisper.cpp](https://github.com/ggml-org/whisper.cpp), [FluidAudio](https://github.com/FluidInference/FluidAudio)) ve `Mind` ([llama.cpp](https://github.com/ggml-org/llama.cpp)). Ortak mantık `Sources/Kit` içinde. Görüntülerdeki toplantılar uydurma, `scripts/demo.py` ile üretiliyor.

## Lisans

[Shitsuji lisansı](LICENSE) kapsamında ticari olmayan amaçlarla uygulamayı ücretsiz kullanabilir, değiştirebilir ve lisans koşullarına uyarak paylaşabilirsin. v2.1.0 ve v2.1.1 dahil daha önce MIT ile yayımlanan sürümlerde [MIT koşulları](LICENSE-MIT.txt) geçerlidir. Üçüncü taraf bileşenlerin ve modellerin kendi lisansları vardır.
