# LiDARScan3D - Mac'siz kurulum

1. github.com'da ücretsiz hesap aç, yeni PUBLIC repo oluştur (ör. lidarscan3d).
2. Bu klasörün İÇERİĞİNİ (Sources, .github, project.yml) repoya yükle.
   Not: .github gizli klasördür; PC'de Git ile push etmek en kolayı:
   git init && git add . && git commit -m init && git branch -M main
   git remote add origin <repo-url> && git push -u origin main
3. Repo > Actions sekmesi > "Build IPA" bitince (~5 dk) Artifacts'tan LiDARScan3D-ipa indir, zip'ten .ipa çıkar.
4. PC'ye Sideloadly (sideloadly.io) kur, iPhone'u kabloyla bağla, .ipa'yı sürükle, Apple ID gir, Start.
5. iPhone: Ayarlar > Genel > VPN ve Cihaz Yönetimi > Apple ID'ne güven. Geliştirici Modu açık olmalı.
6. Ücretsiz Apple ID ile uygulama 7 gün çalışır; Sideloadly/AltStore ile yeniden imzalayarak yenilenir.

Çıktı: PLY/OBJ (renkli), STL (renksiz), mm, Z-yukarı. Güncelleme: Sources içindeki dosyaları değiştirip push et, Actions yeniden derler.
