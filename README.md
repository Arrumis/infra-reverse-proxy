# infra-reverse-proxy

公開入口をまとめるリバースプロキシ用リポジトリです。
トラエフィックを使い、外部から来た通信を各コンテナサービスの内部公開ポートへ振り分けます。

## 使い方

```bash
cp .env.example .env.local
vim .env.local
install -d -m 700 secrets
touch secrets/cloudflare_dns_api_token
chmod 600 secrets/cloudflare_dns_api_token
./scripts/init-layout.sh
docker compose --env-file .env.local up -d
```

`.env.local` の `BASIC_AUTH_PASSWORD` に固有の値を設定してから初期化します。
Compose は DNS 認証ファイルを常にマウントします。Tunnel だけで運用する場合は空の
ファイルを用意できます。Traefik に証明書を取得させる場合は対象ゾーン用の DNS
認証トークンを入れてから起動します。

Traefik の直接接続用証明書を確認する場合は、利用するサービスを指定します。

```bash
CERTIFICATE_SERVICES="infra-reverse-proxy app-wordpress app-tategaki" ./scripts/request-certificates.sh
```

## 変更する値

`.env.example` は公開用の見本です。実際の値は `.env.local` に書きます。

- `DOMAIN`: 公開する親ドメインです。
- `ROOT_HOST`: ブログなど、親ドメイン直下で出すホスト名です。
- `WWW_HOST`: `ROOT_HOST` へ転送する `www` ホスト名です。
- `LAN_BIND_ADDRESS`: 家庭内から直接接続するIPv4アドレスです。
  80・443を外部IPv6を含む全通信機器で待ち受けないために使います。
- `TUNNEL_INTERNAL_PORT`: cloudflaredからだけ接続する、このサーバー内部専用の
  ポートです。
- `TTRSS_HOST` など: 各サービスの公開ホスト名です。
- `LETSENCRYPT_EMAIL`: 証明書通知を受け取るメールアドレスです。
- `BASIC_AUTH_USER` と `BASIC_AUTH_PASSWORD`: 管理系画面の認証情報です。
- `BASIC_AUTH_EXEMPT_SOURCE_RANGES`: 簡易認証を省略してよい送信元アドレス範囲です。
- `WORDPRESS_UPSTREAM` など: 各サービスの転送先です。
- `INFRA_REVERSE_PROXY__...`: 親リポジトリからまとめて設定するときに使います。

## 公開するもの

通常公開:

- ブログ
- 縦書き小説リーダー
- ファイル同期機能
- 棚番帳（追加設定で利用）

簡易認証で保護する管理系:

- サーバー監視画面
- テレビチューナー管理画面
- 録画管理画面
- 番組録画管理画面
- リバースプロキシ管理画面

`BASIC_AUTH_EXEMPT_SOURCE_RANGES`には、既定でローカルアドレス、家庭内ネットワーク、
テイルスケールのIPv4とIPv6を入れています。

## クラウドフレアトンネル

トンネル専用入口は既定で `127.0.0.1:8089` です。Cloudflare の公開ホスト名の
接続先を `http://127.0.0.1:8089` に設定します。ブログ、縦書き小説リーダー、
`www` 転送、認証付きの Munin を扱い、棚番帳は設定した場合に加わります。
この入口の転送ヘッダーはループバックからの接続に限って信頼します。

## 証明書の自動更新

Traefik に直接 HTTPS 接続するときの Let's Encrypt 証明書は、Cloudflare DNS を使って
自動更新します。対象ゾーンだけに DNS 編集とゾーン読み取りを許可した API トークンを、
次のファイルへ保存します。Cloudflare Tunnel のコネクター用トークンは別の認証情報です。

```text
secrets/cloudflare_dns_api_token
```

このファイルは所有者だけが読める権限にし、公開リポジトリへ保存しません。
Traefikには読み取り専用の秘密ファイルとして渡します。

## データ

公開リポジトリに上げるもの:

- `compose.yaml`
- `.env.example`
- `scripts/`
- `templates/`
- `README.md`

公開リポジトリに上げないもの:

- `.env.local`
- `secrets/cloudflare_dns_api_token`
- `data/letsencrypt/acme.json`
- `data/log/`
- 生成済み設定ファイル

## 補足

- 公開回線、固定アドレス、ルーター転送、動的な名前解決はこのリポジトリの担当外です。
- 初回導入は `docker-stack-installer` から呼び出す前提です。

## 管理画面の認証免除

LAN と Tailscale の認証免除範囲は `BASIC_AUTH_EXEMPT_SOURCE_RANGES` で調整できます。
明示的に空欄にすると認証免除を無効にできます。

## 棚番帳を公開する場合

棚番帳に付属する Caddy のポートを他サービスと重複しない番号に変更し、棚番帳側の
`TANABAN_ORIGIN` に実際の HTTPS オリジンを設定します。Traefik 側の
`.env.local` に `TANABAN_HOST` と `TANABAN_GATEWAY_UPSTREAM` を設定すると、
公開リクエストが Caddy に渡り、棚番帳側の認証が使われます。

既存の Traefik 認証を利用する棚番帳は、`TANABAN_HOST` とホスト側の認証ファイルを
引き続き使えます。認証ファイルや運用中の生成済みルーター設定はローカルで管理します。
