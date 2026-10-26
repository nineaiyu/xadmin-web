#!/bin/sh
#

# 旧版本随安装包公开分发的示例私钥（config_init/nginx/cert/server.key）指纹。
# 它等价于无密钥，沿用它的 HTTPS 部署必须拒绝启动。
LEGACY_EXAMPLE_TLS_KEY_SHA256="29df6e7180f93d5e372e4f0b91ff1cf3e350f8135d476d13b2fcd0c4e824c0b7"

config_nginx() {
  config_file=$1
  if [ ! -f "${config_file}" ]; then
    echo "config file ${config_file} not found"
    exit 1
  fi

  if [ -z "${HTTP_PORT}" ]; then
    HTTP_PORT=80
  fi
  if [ -z "${HTTPS_PORT}" ]; then
    HTTPS_PORT=443
  fi
  if [ -z "${USE_LB}" ]; then
    USE_LB=1
  fi

  if [ "${HTTP_PORT}" != "80" ]; then
    sed -i "s@listen 80;@listen ${HTTP_PORT};@g" "${config_file}"
  fi

  if [ -n "${SERVER_NAME}" ]; then
    SERVER_NAME=$(echo "$SERVER_NAME" | sed 's/,/ /g; s/ *$//')
    sed -i "s@# server_name .*;@server_name ${SERVER_NAME};@g" "${config_file}"
  fi

  if [ -n "${CLIENT_MAX_BODY_SIZE}" ]; then
    sed -i "s@client_max_body_size .*;@client_max_body_size ${CLIENT_MAX_BODY_SIZE};@g" /etc/nginx/conf.d/*.conf
  fi

  if [ "${USE_LB}" = "1" ]; then
    sed -i 's@proxy_set_header X-Forwarded-For .*;@proxy_set_header X-Forwarded-For $remote_addr;@g' "${config_file}"
  else
    sed -i 's@proxy_set_header X-Forwarded-For .*;@proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;@g' "${config_file}"
  fi

  if [ "${HTTP_PORT}" != "80" ] || [ "${HTTPS_PORT}" != "443" ]; then
      sed -i 's@proxy_set_header X-Forwarded-Host .*;@proxy_set_header X-Forwarded-Host $host:$server_port;@g' "${config_file}"
  else
      sed -i 's@proxy_set_header X-Forwarded-Host .*;@proxy_set_header X-Forwarded-Host $host;@g' "${config_file}"
  fi

}


config_http() {
  config_file=/etc/nginx/conf.d/http_server.conf
  if [ -f "${config_file}" ]; then
    rm -f "${config_file}"
  fi
  cp -f /etc/nginx/sites-enabled/http_server.conf "${config_file}"

  config_nginx "${config_file}"
}

config_https() {
  config_file=/etc/nginx/conf.d/https_server.conf
  if [ -f "${config_file}" ]; then
    rm -f "${config_file}"
  fi
  cp -f /etc/nginx/sites-enabled/https_server.conf "${config_file}"

  config_nginx "${config_file}"

  # 证书缺失必须 fail-closed：旧版本会静默沿用随包的示例证书（私钥已公开），
  # 等价于没有 TLS。这里要求显式传入证书名，并确认文件真实存在。
  if [ -z "${SSL_CERTIFICATE}" ] || [ -z "${SSL_CERTIFICATE_KEY}" ]; then
    echo "ERROR: HTTPS is enabled, but SSL_CERTIFICATE / SSL_CERTIFICATE_KEY is not set." >&2
    echo "       Import a certificate with './xadmin.sh config ssl', or disable HTTPS_PORT." >&2
    exit 1
  fi
  if [ ! -f "/etc/nginx/cert/${SSL_CERTIFICATE}" ]; then
    echo "ERROR: HTTPS certificate not found: /etc/nginx/cert/${SSL_CERTIFICATE}" >&2
    echo "       Import it with './xadmin.sh config ssl', or disable HTTPS_PORT." >&2
    exit 1
  fi
  if [ ! -f "/etc/nginx/cert/${SSL_CERTIFICATE_KEY}" ]; then
    echo "ERROR: HTTPS certificate key not found: /etc/nginx/cert/${SSL_CERTIFICATE_KEY}" >&2
    echo "       Import it with './xadmin.sh config ssl', or disable HTTPS_PORT." >&2
    exit 1
  fi
  if [ "$(sha256sum "/etc/nginx/cert/${SSL_CERTIFICATE_KEY}" | awk '{print $1}')" = "${LEGACY_EXAMPLE_TLS_KEY_SHA256}" ]; then
    echo "ERROR: the HTTPS key is the example key shipped with old releases and is public." >&2
    echo "       Replace it with your own certificate: './xadmin.sh config ssl'" >&2
    exit 1
  fi

  # HTTPS_PORT 的默认化在 config_nginx() 内提前完成：HTTP 部署不经过本函数，
  # 「非标准端口」判断若读到未定义的 HTTPS_PORT 会恒真，把 X-Forwarded-Host
  # 误改为 $host:$server_port（默认 :80 部署下后端拿到 example.com:80）。
  # 上游统一指向本机 51980（default.conf 的监听端口）。兼容两种模板形态：
  # 新模板是变量 proxy_pass（`set $http_server_upstream ...;`，运行期解析），
  # 升级前的旧配置则保留静态 upstream 的 `server web:8080;` 写法。
  sed -i \
    -e "s@set \$http_server_upstream .*;@set \$http_server_upstream localhost:51980;@g" \
    -e "s@server web:.*;@server localhost:51980;@g" \
    "${config_file}"

  if [ "${HTTPS_PORT}" != "443" ]; then
    sed -i "s@listen 443@listen ${HTTPS_PORT}@g" "${config_file}"
    sed -i "s@https://\$server_name\$request_uri;@https://\$server_name:${HTTPS_PORT}\$request_uri;@g" "${config_file}"
  fi

  sed -i "s@ssl_certificate .*;@ssl_certificate cert/${SSL_CERTIFICATE};@g" "${config_file}"
  sed -i "s@ssl_certificate_key .*;@ssl_certificate_key cert/${SSL_CERTIFICATE_KEY};@g" "${config_file}"
  if [ -n "${CLIENT_MAX_BODY_SIZE}" ]; then
    sed -i "s@client_max_body_size .*;@client_max_body_size ${CLIENT_MAX_BODY_SIZE};@g" "${config_file}"
  fi
}

config_gzip() {
  if [ "${GZIP}" = "off" ]; then
    sed -i "s@gzip .*;@gzip ${GZIP};@g" /etc/nginx/nginx.conf
  fi
}

main() {
  if [ -f "/etc/nginx/sites-enabled/https_server.conf" ]; then
    config_https
  else
    config_http
  fi
  config_gzip
}

main
