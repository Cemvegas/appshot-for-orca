# Kimlik doğrulama kavramı tek ChatIdentity modülünde

"Seçili sekme gerçekten hedef chat mi?" kavramı ~10 fonksiyona ve ~400 satıra dağılmıştı (titleMatches, matchSession, aligned/matches/addedChat, targetTab/pin, pendingSelection, agrees, stillSelected). Son üç hata döngüsü — split view, diff önizleme sekmeleri, fork başlık süslemesi — bu kümeye indi ve her düzeltme birden çok predicat'ı eşzamanlı değiştirmeyi gerektirdi. Karar: kavram tek bir derin modülde, `ChatIdentity`'de toplandı; küçük bir arayüz (resolve / pin / capture / verify) dışarıya açıldı, eski predicat'lar modülün içine indirildi.

## Considered Options

- Aşamalı (strangler) taşıma: reddedildi — predicat'lar birbirine sıkı bağlıydı (ör. `agrees` ile `aligned` yalnızca başlık kontrolünde ayrışıyor); tek geçiş daha güvenli, çünkü `tests/sessions.swift` mevcut davranışın spesifikasyonu olarak korunuyor.
- Üç durumlu `Bool?` (true/false/nil): reddedildi — "yeniden dene" (nil) ile "kaybetti" (false) ayrımı çağrı noktalarında sessizce karışıyordu; kapalı `Outcome` enum'u (confirmed / undetermined / lost) her sonucu adlandırır ve dönüşüm noktalarında derleyiciye denetlenir.

## Consequences

- "Doğru chat'te miyim?" bilgisi tek yerde yaşar; kimlik değişikliği locality ve test leverage'i sağlar.
- `sessionValid` kapanışındaki `destination` yan etkisi (yapıştırma politikası, kimlik değil) bilinçli olarak modül dışında bırakıldı.
- `verify`'ın anchored/yeniden yerleşim yolunda composer tembel okunur; eski performans karakteristiği korunur.