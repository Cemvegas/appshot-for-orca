# AppShot for Orca

AppShot for Orca, macOS'ta iki Command tuşuyla ön plandaki pencereyi yakalayıp görseli Orca sohbet taslağına ekleyen bir eklentidir. Bu sözlük, eklentinin hedef aldığı Orca arayüzü kavramlarını ve teslim akışını tanımlar.

## Orca arayüzü

**chat (sohbet)**:
Orca'da bir oturum; kalıcı kimliği bir UUID'dir ve çalışma alanı veritabanında bir sekme olarak temsil edilir.
_Avoid_: session (kodda `session` yalnızca bu kimliği taşır), konuşma.

**tab (sekme)**:
Çalışma alanı veritabanındaki bir satır; bir **chat**'i veya bir editör dosyasını temsil eder. Orca bazı **chat** sekmelerinin başlıklarını arayüzde süsler (ör. bir fork "Fork: <başlık>" olarak gösterilir), oysa veritabanı düz başlığı saklar.
_Avoid_: panel, bölüm.

**group (sekme grubu)**:
Sekmelerin kümesi; her grubun aynı anda bir etkin sekmesi vardır. Bölünmüş görünüm (split view), birden çok **group**'un ayrı ayrı bir sekme seçmesidir.
_Avoid_: klasör, kategori.

**composer (mesaj kutusu)**:
Bir **chat**'in mesaj giriş alanı. Ekran-değerşliği (AX) nesne kimliği, kimlik doğrulamanın bir parçasıdır.
_Avoid_: input kutusu, textbox.

## Kimlik ve teslim

**kimlik (identity)**:
"Seçili sekme gerçekten hedef **chat** mi?" sorusunun cevabı. Bir hedefi görünür bir **tab**'a ve onun canlı AX nesnelerine bağlar; başlık süslemeleri, yerelleştirilmiş başlıklar ve split view bu bağa sadık kalmalıdır.
_Avoid_: eşleşme, hedef doğrulaması.

**ChatIdentity**:
Kimlik kavramının sahibi tek modül: hedefi çözer, yakalama anında kimliği sabitler ve sabitlenen kimliğin hâlâ geçerli olduğunu doğrular.
_Avoid_: Verification, SessionMatch (eski dağınık adlar).

**Anchor (çapa)**:
Doğrulanmış bir kimlik bağının kendisi: veritabanı düzeni ve canlı AX nesneleri birlikte sabitlenir. Yalnızca veritabanı anlık görüntüsü tek başına bir **chat**'i tanımlayamaz.
_Avoid_: snapshot (sabitlenmiş kimliğin kendisi değildir).

**capture (yakalama)**:
Kaynak uygulamadan ayrılmadan önce hedef **chat**'in kimliğini sabitleme adımı.
_Avoid_: görüntü alma (bu, yakalamadan sonraki teslimin bir parçasıdır).

**delivery (teslim)**:
Yakalanan görselin Orca **chat** taslağına yapıştırılma akışı; hedefin hâlâ geçerli olduğunu her adımda yeniden doğrular.
_Avoid_: paste (kodda `paste` teslimin bir adımıdır).