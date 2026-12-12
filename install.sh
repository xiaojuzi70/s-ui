#!/bin/bash

red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
plain='\033[0m'

cur_dir=$(pwd)

# check root
[[ $EUID -ne 0 ]] && echo -e "${red}Fatal error: ${plain} Please run this script with root privilege \n " && exit 1

# Check OS and set release variable
if [[ -f /etc/os-release ]]; then
    source /etc/os-release
    release=$ID
elif [[ -f /usr/lib/os-release ]]; then
    source /usr/lib/os-release
    release=$ID
else
    echo "Failed to check the system OS, please contact the author!" >&2
    exit 1
fi
echo "The OS release is: $release"

arch() {
    case "$(uname -m)" in
    x86_64 | x64 | amd64) echo 'amd64' ;;
    i*86 | x86) echo '386' ;;
    armv8* | armv8 | arm64 | aarch64) echo 'arm64' ;;
    armv7* | armv7 | arm) echo 'armv7' ;;
    armv6* | armv6) echo 'armv6' ;;
    armv5* | armv5) echo 'armv5' ;;
    s390x) echo 's390x' ;;
    *) echo -e "${green}Unsupported CPU architecture! ${plain}" && rm -f install.sh && exit 1 ;;
    esac
}

echo "arch: $(arch)"

install_base() {
    case "${release}" in
    centos | almalinux | rocky | oracle)
        yum -y update && yum install -y -q wget curl tar tzdata
        ;;
    fedora)
        dnf -y update && dnf install -y -q wget curl tar tzdata
        ;;
    arch | manjaro | parch)
        pacman -Syu && pacman -Syu --noconfirm wget curl tar tzdata
        ;;
    opensuse-tumbleweed)
        zypper refresh && zypper -q install -y wget curl tar timezone
        ;;
    *)
        apt-get update && apt-get install -y -q wget curl tar tzdata
        ;;
    esac
}

# Read from the terminal even when this script is piped in (curl | bash)
read_tty() {
    if [[ -r /dev/tty ]]; then
        read "$@" < /dev/tty
    else
        read "$@"
    fi
}

config_after_install() {
    echo -e "${yellow}Migration... ${plain}"
    /usr/local/s-ui/sui migrate

    # Custom install flow: the user sets the panel port, username and
    # password. No SSL certificate is required (plain HTTP) and no random
    # credentials or random panel path are generated: the panel path is
    # fixed to /app/ and the subscription path to /sub/.
    # Values can also be preset via SUI_PANEL_PORT / SUI_USERNAME / SUI_PASSWORD.
    echo -e "${yellow}请设置面板信息（不需要 SSL 证书，面板地址固定为 /app/）${plain}"

    config_port="${SUI_PANEL_PORT:-}"
    while true; do
        if [[ -z "$config_port" ]]; then
            read_tty -p "请输入面板端口（回车默认 2095）: " config_port
            config_port="${config_port:-2095}"
        fi
        if [[ "$config_port" =~ ^[0-9]+$ ]] && (( config_port >= 1 && config_port <= 65535 )); then
            break
        fi
        echo -e "${red}端口无效，请输入 1-65535 之间的数字${plain}"
        config_port=""
    done

    config_account="${SUI_USERNAME:-}"
    while [[ -z "$config_account" ]]; do
        read_tty -p "请输入面板用户名: " config_account
    done

    config_password="${SUI_PASSWORD:-}"
    while [[ -z "$config_password" ]]; do
        read_tty -s -p "请输入面板密码: " config_password
        echo
        [[ -z "$config_password" ]] && continue
        read_tty -s -p "请再输入一次面板密码: " config_password_confirm
        echo
        if [[ "$config_password" != "$config_password_confirm" ]]; then
            echo -e "${red}两次输入的密码不一致，请重新输入${plain}"
            config_password=""
        fi
    done

    # Subscription keeps its default port/path, unless it would clash
    # with the panel port the user just chose.
    config_subPort=2096
    [[ "$config_port" == "2096" ]] && config_subPort=2097

    echo -e "${yellow}Initializing, please wait...${plain}"
    /usr/local/s-ui/sui setting -port "$config_port" -path /app/ -subPort "$config_subPort" -subPath /sub/
    /usr/local/s-ui/sui admin -username "$config_account" -password "$config_password"

    echo -e "${green}面板设置完成：${plain}"
    echo -e "面板地址: http://<服务器IP>:${config_port}/app/"
    echo -e "用户名: ${config_account}"
    echo -e "订阅端口: ${config_subPort}，订阅路径: /sub/"
}

prepare_services() {
    if [[ -f "/etc/systemd/system/sing-box.service" ]]; then
        echo -e "${yellow}Stopping sing-box service... ${plain}"
        systemctl stop sing-box
        rm -f /usr/local/s-ui/bin/sing-box /usr/local/s-ui/bin/runSingbox.sh /usr/local/s-ui/bin/signal
    fi
    if [[ -e "/usr/local/s-ui/bin" ]]; then
        echo -e "###############################################################"
        echo -e "${green}/usr/local/s-ui/bin${red} directory exists yet!"
        echo -e "Please check the content and delete it manually after migration ${plain}"
        echo -e "###############################################################"
    fi
    systemctl daemon-reload
}

install_s-ui() {
    cd /tmp/

    if [ $# == 0 ]; then
        last_version=$(curl -Ls "https://api.github.com/repos/alireza0/s-ui/releases/latest" | grep '"tag_name":' | sed -E 's/.*"([^"]+)".*/\1/')
        if [[ ! -n "$last_version" ]]; then
            echo -e "${red}Failed to fetch s-ui version, it maybe due to Github API restrictions, please try it later${plain}"
            exit 1
        fi
        echo -e "Got s-ui latest version: ${last_version}, beginning the installation..."
        wget -N --no-check-certificate -O /tmp/s-ui-linux-$(arch).tar.gz https://github.com/alireza0/s-ui/releases/download/${last_version}/s-ui-linux-$(arch).tar.gz
        if [[ $? -ne 0 ]]; then
            echo -e "${red}Downloading s-ui failed, please be sure that your server can access Github ${plain}"
            exit 1
        fi
    else
        last_version=$1
        url="https://github.com/alireza0/s-ui/releases/download/${last_version}/s-ui-linux-$(arch).tar.gz"
        echo -e "Beginning the install s-ui v$1"
        wget -N --no-check-certificate -O /tmp/s-ui-linux-$(arch).tar.gz ${url}
        if [[ $? -ne 0 ]]; then
            echo -e "${red}download s-ui v$1 failed,please check the version exists${plain}"
            exit 1
        fi
    fi

    if [[ -e /usr/local/s-ui/ ]]; then
        systemctl stop s-ui
    fi

    tar zxvf s-ui-linux-$(arch).tar.gz
    rm s-ui-linux-$(arch).tar.gz -f

    chmod +x s-ui/sui s-ui/s-ui.sh
    cp s-ui/s-ui.sh /usr/bin/s-ui
    # Use the management script from this fork so that menu updates keep
    # the custom install flow above (fall back to the bundled one).
    if wget -q -O /tmp/s-ui.sh.fork https://raw.githubusercontent.com/xiaojuzi70/s-ui/main/s-ui.sh && [[ -s /tmp/s-ui.sh.fork ]]; then
        cp -f /tmp/s-ui.sh.fork /usr/bin/s-ui
    fi
    rm -f /tmp/s-ui.sh.fork
    chmod +x /usr/bin/s-ui
    cp -rf s-ui /usr/local/
    cp -f s-ui/*.service /etc/systemd/system/
    rm -rf s-ui

    config_after_install
    prepare_services

    systemctl enable s-ui --now

    echo -e "${green}s-ui v${last_version}${plain} installation finished, it is up and running now..."
    echo -e "You may access the Panel with following URL(s):${green}"
    /usr/local/s-ui/sui uri
    echo -e "${plain}"
    echo -e ""
    s-ui help
}

echo -e "${green}Executing...${plain}"
install_base
install_s-ui $1
