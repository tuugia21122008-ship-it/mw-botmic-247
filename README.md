# MiniWorld 24/7 Discord Bot & BotMic (GitHub Actions Free)

Gói triển khai miễn phí 100% trên **GitHub Actions (`windows-latest`)** cho toàn bộ `mw_bot.exe` + `mw_voice.exe` + `mw_voice_bridge.py` (`discord.py[voice]` + `davey==0.1.7` + VB-Cable WASAPI Loopback).

## Cách bật chạy 24/7 miễn phí (4 bước)

1. **Tạo 1 repo Public trên GitHub** (repo Public được miễn phí không giới hạn phút GitHub Actions; file `.gitignore` đã chặn sẵn `token.txt` và `mw_bot_pool.json` để không bao giờ lộ token/acc).
2. **Đẩy toàn bộ thư mục `github_botmic_deploy` này lên repo đó.**
3. **Thêm 2 Secrets** tại `Settings -> Secrets and variables -> Actions -> New repository secret`:
   - `DISCORD_TOKEN`: dán nội dung file `..\token.txt`
   - `MW_BOT_POOL_JSON`: dán nội dung file `..\mw_bot_pool.json`
   - *(Tùy chọn)* Vào tab `Variables` thêm `MW_AUTO_BOTMIC_UID` nếu muốn bot tự vào nghe sẵn 1 UID phòng mỗi lần khởi động.
4. **Bật quyền tự nối chu kỳ 5h30p:**
   - Vào `Settings -> Actions -> General -> Workflow permissions` → chọn **Read and write permissions** → Save.
   - Vào tab **Actions** → chọn **MiniWorld 24/7 Bot & BotMic (Windows)** → bấm **Run workflow**.

> **Lưu ý:** Khi treo trên GitHub Actions thì nhớ **tắt `mw_bot.exe` trên PC** để tránh 2 máy chạy trùng 1 bot token Discord.
