#!/bin/bash
set -eo pipefail
sudo apt-get update && sudo apt-get install nginx -y

sudo systemctl enable nginx
sudo systemctl start nginx

# UPSTREAM set: answer port 80 with what that server says.
if [ -n "$UPSTREAM" ]; then
  sudo tee /etc/nginx/sites-available/default > /dev/null <<EOF
server {
    listen 80 default_server;
    client_max_body_size 0;
    location / {
        proxy_pass $UPSTREAM;
        proxy_http_version 1.1;
        proxy_set_header Host \$http_host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
    }
}
EOF
  sudo nginx -t
  sudo systemctl reload nginx
fi
