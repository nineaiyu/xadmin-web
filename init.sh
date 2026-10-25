#!/bin/sh
#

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

  if [ "${USE_LB}" == "1" ]; then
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

  # HTTPS_PORT 的默认化在 config_nginx() 内提前完成：HTTP 部署不经过本函数，
  # 「非标准端口」判断若读到未定义的 HTTPS_PORT 会恒真，把 X-Forwarded-Host
  # 误改为 $host:$server_port（默认 :80 部署下后端拿到 example.com:80）。
  sed -i "s@server web:.*;@server localhost:51980;@g" "${config_file}"

  if [ "${HTTPS_PORT}" != "443" ]; then
    sed -i "s@listen 443@listen ${HTTPS_PORT}@g" "${config_file}"
    sed -i "s@https://\$server_name\$request_uri;@https://\$server_name:${HTTPS_PORT}\$request_uri;@g" "${config_file}"
  fi

  if [ -n "${SSL_CERTIFICATE}" ] && [ -f "/etc/nginx/cert/${SSL_CERTIFICATE}" ]; then
    sed -i "s@ssl_certificate .*;@ssl_certificate cert/${SSL_CERTIFICATE};@g" "${config_file}"
  fi
  if [ -n "${SSL_CERTIFICATE_KEY}" ] && [ -f "/etc/nginx/cert/${SSL_CERTIFICATE_KEY}" ]; then
    sed -i "s@ssl_certificate_key .*;@ssl_certificate_key cert/${SSL_CERTIFICATE_KEY};@g" "${config_file}"
  fi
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
