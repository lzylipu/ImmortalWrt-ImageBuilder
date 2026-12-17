#!/bin/bash
# Log file for debugging
# 先读取悟空上游 25.12 APK 插件文件，再应用 LZY 汇总选择文件（只引用上游已有包组）
CUSTOM_PACKAGES=""
source shell/apk-custom-packages.sh
if [ -f shell/apply-package-selection.sh ]; then
  UPSTREAM_PACKAGE_FILE="shell/apk-custom-packages.sh" PACKAGE_SOURCE="apk" source shell/apply-package-selection.sh
fi
echo "第三方apk软件包: $CUSTOM_PACKAGES"
LOGFILE="/tmp/uci-defaults-log.txt"
echo "Starting 99-custom.sh at $(date)" >> $LOGFILE
echo "编译固件大小为: $PROFILE MB"
echo "Include Docker: $INCLUDE_DOCKER"

echo "Create pppoe-settings"
mkdir -p  /home/build/immortalwrt/files/etc/config

# 创建pppoe配置文件 yml传入环境变量ENABLE_PPPOE等 写入配置文件 供99-custom.sh读取
cat << EOF > /home/build/immortalwrt/files/etc/config/pppoe-settings
enable_pppoe=${ENABLE_PPPOE}
pppoe_account=${PPPOE_ACCOUNT}
pppoe_password=${PPPOE_PASSWORD}
EOF

echo "cat pppoe-settings"
cat /home/build/immortalwrt/files/etc/config/pppoe-settings

if [ -z "$CUSTOM_PACKAGES" ]; then
  echo "⚪️ 未选择 任何第三方软件包"
else
  # ============= 同步第三方插件库==============
  # 同步第三方软件仓库run/apk
  echo "🔄 正在同步第三方/本地 APK 仓库 Cloning run file repo..."
  git clone --depth=1 https://github.com/wukongdaily/apk.git /tmp/store-apk-repo

  # 拷贝 run/x86 下所有 run 文件和apk文件 到 extra-packages 目录
  mkdir -p /home/build/immortalwrt/extra-packages
  cp -r /tmp/store-apk-repo/run/x86/* /home/build/immortalwrt/extra-packages/

  echo "✅ Run files copied to extra-packages:"
  # 解压并拷贝apk到packages目录
  sh shell/apk-prepare-packages.sh
  ls -lah /home/build/immortalwrt/packages/
fi


# 下载同版本 IPsec/XFRM kmod APK（可选，用于 Docker IKEv2）
if [ -f shell/ipsec-kmods.sh ]; then
  bash shell/ipsec-kmods.sh
fi

# 输出调试信息
echo "$(date '+%Y-%m-%d %H:%M:%S') - 开始构建固件..."

# ============= imm仓库内的插件==============
# 定义所需安装的包列表 下列插件你都可以自行删减
PACKAGES=""
PACKAGES="$PACKAGES curl"
PACKAGES="$PACKAGES luci-i18n-diskman-zh-cn"
PACKAGES="$PACKAGES luci-i18n-firewall-zh-cn"
# [LZY] 只保留默认 bootstrap + MaoFan 主题，旧 Argon 主题三件套不再内置
# PACKAGES="$PACKAGES luci-theme-argon"
# PACKAGES="$PACKAGES luci-app-argon-config"
# PACKAGES="$PACKAGES luci-i18n-argon-config-zh-cn"
#25.12
PACKAGES="$PACKAGES luci-i18n-package-manager-zh-cn"
PACKAGES="$PACKAGES luci-i18n-ttyd-zh-cn"
PACKAGES="$PACKAGES openssh-sftp-server"

# 文件管理器
PACKAGES="$PACKAGES luci-i18n-filemanager-zh-cn"
# ======== shell/apk-custom-packages.sh =======
# 合并imm仓库以外的第三方插件 暂时注释
PACKAGES="$PACKAGES $CUSTOM_PACKAGES"


# 添加 IPsec/XFRM kmod 包名（APK 已由 shell/ipsec-kmods.sh 放入本地 packages 目录）
if [ -s /tmp/ipsec-kmod-packages.env ]; then
    PACKAGES="$PACKAGES $(cat /tmp/ipsec-kmod-packages.env)"
    echo "Adding IPsec/XFRM kmod packages"
fi

# 判断是否需要编译 Docker 插件
if [ "$INCLUDE_DOCKER" = "yes" ]; then
    PACKAGES="$PACKAGES luci-i18n-dockerman-zh-cn"
    echo "Adding package: luci-i18n-dockerman-zh-cn"
fi

# 若构建openclash 则添加内核
if echo "$PACKAGES" | grep -q "luci-app-openclash"; then
    echo "✅ 已选择 luci-app-openclash，添加 openclash core"
    mkdir -p files/etc/openclash/core
    # Download clash_meta (容错，wget|tar 管道 SIGPIPE 不致死)
    META_URL="https://raw.githubusercontent.com/vernesong/OpenClash/core/master/meta/clash-linux-amd64-v1.tar.gz"
    wget --tries=5 --retry-connrefused --waitretry=2 --timeout=60 -qO- "$META_URL" \
      | tar xOvz > files/etc/openclash/core/clash_meta 2>/dev/null || true
    if [ -s files/etc/openclash/core/clash_meta ]; then
        chmod +x files/etc/openclash/core/clash_meta
        echo "✅ clash_meta 已下载 ($(wc -c < files/etc/openclash/core/clash_meta) bytes)"
    else
        echo "⚠️ openclash core 下载失败（网络抖动），固件将不带 clash_meta，可后续手动下载"
    fi
    # Download GeoIP and GeoSite (容错)
    wget --tries=5 --timeout=60 -q https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat -O files/etc/openclash/GeoIP.dat || true
    wget --tries=5 --timeout=60 -q https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat -O files/etc/openclash/GeoSite.dat || true
    # Download latest openclash Client (容错)
    URL=$(curl -fsSL --retry 5 --retry-delay 2 https://api.github.com/repos/vernesong/OpenClash/releases/latest \
      | grep "browser_download_url.*apk" \
      | head -n1 \
      | cut -d '"' -f 4 || true)
    if [ -n "$URL" ]; then
        echo "OpenClash latest apk: $URL"
        wget --tries=5 --timeout=60 -q "$URL" -P /home/build/immortalwrt/packages/ || echo "⚠️ OpenClash apk 下载失败，跳过"
    else
        echo "⚠️ 未能解析 OpenClash latest release URL，跳过"
    fi
else
    echo "⚪️ 未选择 luci-app-openclash"
fi

if echo "$PACKAGES" | grep -q "luci-app-ssr-plus"; then
    echo "✅ 已选择 luci-app-ssr-plus，添加 mihomo core"
    mkdir -p files/usr/bin
    # Download mihomo (容错，避免 wget|gzip SIGPIPE 致死)
    MIHOMO_URL="https://github.com/MetaCubeX/mihomo/releases/download/v1.19.24/mihomo-linux-amd64-compatible-v1.19.24.gz"
    wget --tries=5 --retry-connrefused --waitretry=2 --timeout=60 -qO- "$MIHOMO_URL" | gzip -dc > files/usr/bin/mihomo 2>/dev/null || true
    if [ -s files/usr/bin/mihomo ]; then
        chmod +x files/usr/bin/mihomo
        echo "✅ 已下载 mihomo core ($(wc -c < files/usr/bin/mihomo) bytes)"
        ls -lah files/usr/bin
    else
        echo "⚠️ mihomo core 下载失败，固件将不带 mihomo，可后续手动下载"
        rm -f files/usr/bin/mihomo
    fi
else
    echo "⚪️ 未选择 luci-app-ssr-plus"
fi


# ============= Custom Inject: luci-app-ipsec-hwdsl2 (Direct File Integration) ==============
if echo "$PACKAGES" | grep -q "luci-app-ipsec-hwdsl2"; then
    echo "🛡️ 已选择 luci-app-ipsec-hwdsl2，开始从 GitHub 拉取并固化前端与后端文件..."
    rm -rf /tmp/ipsec-hwdsl2-src
    if git clone --depth=1 https://github.com/lzylipu/luci-app-ipsec-hwdsl2.git /tmp/ipsec-hwdsl2-src; then
        # Copy backend files (rpcd ucode, ACL, menu, uci-defaults)
        mkdir -p files/usr/share/rpcd/ucode
        mkdir -p files/usr/share/rpcd/acl.d
        mkdir -p files/usr/share/luci/menu.d
        mkdir -p files/etc/uci-defaults
        
        cp -v /tmp/ipsec-hwdsl2-src/root/usr/share/rpcd/ucode/ipsec_hwdsl2.uc files/usr/share/rpcd/ucode/
        cp -v /tmp/ipsec-hwdsl2-src/root/usr/share/rpcd/acl.d/luci-app-ipsec-hwdsl2.json files/usr/share/rpcd/acl.d/
        cp -v /tmp/ipsec-hwdsl2-src/root/usr/share/luci/menu.d/luci-app-ipsec-hwdsl2.json files/usr/share/luci/menu.d/
        cp -v /tmp/ipsec-hwdsl2-src/root/etc/uci-defaults/80-ipsec-hwdsl2 files/etc/uci-defaults/
        
        # Copy frontend JS views
        mkdir -p files/www/luci-static/resources/view/ipsec-hwdsl2
        cp -v /tmp/ipsec-hwdsl2-src/htdocs/luci-static/resources/view/ipsec-hwdsl2/* files/www/luci-static/resources/view/ipsec-hwdsl2/
        
        # We integrate the code directly via rootfs injection, so remove the raw package token from make image packages list
        # to prevent apk from searching in online feeds for a package it does not know.
        PACKAGES=$(echo "$PACKAGES" | sed 's/luci-app-ipsec-hwdsl2//')
        echo "✅ luci-app-ipsec-hwdsl2 源码文件已成功固化到 rootfs (files/) 目录，且已从 make image 包列表中移出"
    else
        echo "⚠️ 警告: 从 GitHub 拉取 luci-app-ipsec-hwdsl2 源码失败，本次固件构建可能不带此面板！"
    fi
else
    echo "⚪️ 未选择 luci-app-ipsec-hwdsl2"
fi


# ============= Custom Inject: luci-theme-maofan (Direct Files Integration) ==============
# 由本仓 shell/package-selection.conf 的 `inject luci-theme-maofan` 行控制开关。
# MaoFan 主题三件套 (maofan-data / luci-app-maofan / luci-theme-maofan) 上游只发 .ipk，
# 且是纯 JS/ucode/字体等静态文件（无交叉编译产物），故直接解开 data.tar.gz 固化进 files/，
# 不经过 apk 仓库。版本号可用环境变量 MAOFAN_VERSION 覆盖，默认 1.3.0。
if grep -qE '^[[:space:]]*inject[[:space:]]+luci-theme-maofan([[:space:]]|$)' shell/package-selection.conf; then
    echo "🎨 已选择 luci-theme-maofan，开始下载并固化 MaoFan 主题文件..."
    MAOFAN_REPO="huladabang/luci-theme-maofan"
    MAOFAN_VER="${MAOFAN_VERSION:-1.3.0}"
    MAOFAN_VER="${MAOFAN_VER#v}"
    MAOFAN_BASE="https://github.com/${MAOFAN_REPO}/releases/download/v${MAOFAN_VER}"
    MAOFAN_TMP="/tmp/maofan-pkgs"
    rm -rf "$MAOFAN_TMP" && mkdir -p "$MAOFAN_TMP"

    MAOFAN_FILES="maofan-data_${MAOFAN_VER}-r1_all.ipk luci-app-maofan_${MAOFAN_VER}-r1_all.ipk luci-theme-maofan_${MAOFAN_VER}-r1_all.ipk maofan-stun-linux-amd64 SHA256SUMS.txt"
    MAOFAN_DL_OK=1
    for f in $MAOFAN_FILES; do
        if ! curl -fsSL --retry 5 --retry-delay 3 --connect-timeout 15 --max-time 120 \
            -o "$MAOFAN_TMP/$f" "${MAOFAN_BASE}/${f}"; then
            echo "❌ MaoFan 资源下载失败: ${f}"
            MAOFAN_DL_OK=0
            break
        fi
    done
    if [ "$MAOFAN_DL_OK" = "1" ] && command -v sha256sum >/dev/null 2>&1; then
        if (cd "$MAOFAN_TMP" && sed 's/ \*//' SHA256SUMS.txt | grep -E '  (maofan-data_|luci-app-maofan_|luci-theme-maofan_|maofan-stun-linux-amd64$)' | sha256sum -c - >/dev/null 2>&1); then
            echo "✅ MaoFan 安装包 SHA256 校验通过"
        else
            echo "❌ MaoFan 安装包 SHA256 校验失败"
            MAOFAN_DL_OK=0
        fi
    fi
    if [ "$MAOFAN_DL_OK" != "1" ]; then
        echo "❌ MaoFan 主题固化失败，固件将缺失主题。请检查网络或上游 Release 版本 v${MAOFAN_VER} 是否存在。"
    else
        mkdir -p files
        for ipk in "maofan-data_${MAOFAN_VER}-r1_all.ipk" "luci-app-maofan_${MAOFAN_VER}-r1_all.ipk" "luci-theme-maofan_${MAOFAN_VER}-r1_all.ipk"; do
            tar -xzf "$MAOFAN_TMP/$ipk" -O ./data.tar.gz | tar -xzf - -C files/ || { echo "❌ 解包 ${ipk} 失败"; MAOFAN_DL_OK=0; break; }
        done
        if [ -s "$MAOFAN_TMP/maofan-stun-linux-amd64" ]; then
            mkdir -p files/usr/libexec
            install -m 0755 "$MAOFAN_TMP/maofan-stun-linux-amd64" files/usr/libexec/maofan-stun
        fi
        # 首次开机自动启用 MaoFan 主题并开启流量采集器（等价于 install.sh 的 --enable 行为）
        mkdir -p files/etc/uci-defaults
        cat > files/etc/uci-defaults/99-maofan-activate <<'MAOFAN_EOF'
#!/bin/sh
# ImageBuilder 构建时注入：首次开机注册并启用 MaoFan 主题，开启流量采集器
uci -q set luci.themes.Maofan='/luci-static/maofan'
uci -q set luci.main.mediaurlbase='/luci-static/maofan'
uci -q commit luci
[ -x /etc/init.d/maofan-collector ] && /etc/init.d/maofan-collector enable >/dev/null 2>&1
exit 0
MAOFAN_EOF
        chmod +x files/etc/uci-defaults/99-maofan-activate
        echo "✅ MaoFan ${MAOFAN_VER} 已固化到 files/ (主题/仪表盘/配置/uci-defaults/maofan-stun)"
    fi
else
    echo "⚪️ 未选择 luci-theme-maofan"
fi


# 构建镜像
echo "$(date '+%Y-%m-%d %H:%M:%S') - Building image with the following packages:"
echo "$PACKAGES"

make image PROFILE="generic" PACKAGES="$PACKAGES" FILES="/home/build/immortalwrt/files" ROOTFS_PARTSIZE=$PROFILE

if [ $? -ne 0 ]; then
    echo "$(date '+%Y-%m-%d %H:%M:%S') - Error: Build failed!"
    exit 1
fi

echo "$(date '+%Y-%m-%d %H:%M:%S') - Build completed successfully."


# 将生成的 img 镜像转为稀疏文件后重新 gzip，消除 dd 填零产生的巨型文件
# 60GB 零填充镜像 → sparse 后实际只读 ~200MB → gzip 速度提升 100 倍
echo "$(date '+%Y-%m-%d %H:%M:%S') - Optimizing image (sparse + re-gzip)..."
IMG_DIR="/home/build/immortalwrt/bin/targets/x86/64"
for IMG in "$IMG_DIR"/*-combined-efi.img; do
    [ -f "$IMG" ] || continue
    ACTUAL_MB=$(($(du -s "$IMG" | cut -f1) / 1024))
    APPARENT_MB=$(($(du -s --apparent-size "$IMG" | cut -f1) / 1024))
    echo "  $(basename $IMG): actual=${ACTUAL_MB}MB apparent=${APPARENT_MB}MB"
    if [ "$ACTUAL_MB" -lt "$APPARENT_MB" ]; then
        echo "  → converting to sparse..."
        cp --sparse=always "$IMG" "${IMG}.sparse"
        mv "${IMG}.sparse" "$IMG"
        echo "  → re-gzipping (this replaces the slow upstream gzip of 60GB zeros)..."
        GZ="${IMG}.gz"
        gzip -c "$IMG" > "$GZ"
        echo "  → done: $(basename $GZ) = $(($(du -s "$GZ" | cut -f1) / 1024))MB"
    fi
done
echo "$(date '+%Y-%m-%d %H:%M:%S') - Image optimization done."
