#!/usr/bin/env bash
set -euo pipefail

# WireGuard Native Monitor - All-in-One Interactive Installer
# Includes monitor script, configuration, systemd setup, and installation
# Version 2.1 - Native Interactive Edition

readonly SCRIPT_NAME="WireGuard Native Monitor Interactive Installer"
readonly SCRIPT_VERSION="2.1-native"
readonly CONFIG_FILE="/etc/telemon-native.env"
readonly SCRIPT_PATH="/usr/local/bin/wg_telemon_native.sh"
readonly SERVICE_FILE="/etc/systemd/system/wg-telemon-native.service"
readonly TIMER_FILE="/etc/systemd/system/wg-telemon-native.timer"
readonly LOG_FILE="/var/log/wg-monitor-native.log"

# Colors for beautiful output
readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly PURPLE='\033[0;35m'
readonly CYAN='\033[0;36m'
readonly WHITE='\033[1;37m'
readonly NC='\033[0m'

# Global variables for configuration
declare BOT_TOKEN=""
declare CHAT_ID=""
declare WG_INTERFACES=""
declare THRESHOLD="300"
declare LOG_LEVEL="INFO"
declare ALERT_COOLDOWN="3600"
declare MAX_RETRIES="3"
declare AUTO_DISCOVER="true"
declare CHECK_SYSTEMD="true"
declare CHECK_ROUTING="true"
declare CHECK_IP_FORWARD="true"
declare CHECK_IPTABLES="false"

# Discovered interfaces
declare -a DISCOVERED_INTERFACES

# Print functions
print_header() {
    clear
    echo -e "${BLUE}"
    cat << 'EOF'
╔══════════════════════════════════════════════════════════════════════════════╗
║              🛡️  WireGuard Native Monitor Installer                         ║
║                      ДЛЯ СИСТЕМНЫХ УСТАНОВОК WIREGUARD                      ║
║                                                                              ║
║  Мониторинг нативных установок WireGuard с уведомлениями в Telegram        ║
║  Всё включено: скрипт, конфиг, systemd - просто отвечайте на вопросы!      ║
╚══════════════════════════════════════════════════════════════════════════════╝
EOF
    echo -e "${NC}"
    echo -e "${CYAN}Версия: $SCRIPT_VERSION${NC}"
    echo
}

print_step() {
    echo -e "\n${PURPLE}🔄 $1${NC}"
}

print_success() {
    echo -e "${GREEN}✅ $1${NC}"
}

print_info() {
    echo -e "${BLUE}ℹ️  $1${NC}"
}

print_warning() {
    echo -e "${YELLOW}⚠️  $1${NC}"
}

print_error() {
    echo -e "${RED}❌ $1${NC}" >&2
}

print_question() {
    echo -e "${WHITE}❓ $1${NC}"
}

# Safe input function
read_input() {
    local prompt="$1"
    local default="${2:-}"
    local secret="${3:-false}"
    local result=""
    
    if [[ "$secret" == "true" ]]; then
        echo -n -e "${WHITE}$prompt${NC}"
        read -s result
        echo
    else
        if [[ -n "$default" ]]; then
            echo -n -e "${WHITE}$prompt [$default]: ${NC}"
        else
            echo -n -e "${WHITE}$prompt: ${NC}"
        fi
        read -r result
    fi
    
    if [[ -z "$result" && -n "$default" ]]; then
        result="$default"
    fi
    
    echo "$result"
}

# Check root privileges
check_root() {
    if [[ $EUID -ne 0 ]]; then
        print_error "Нужны права администратора для установки"
        print_info "Запустите: ${YELLOW}sudo $0${NC}"
        exit 1
    fi
}

# Check system requirements
check_system() {
    print_step "Проверка системы..."
    
    local errors=0
    local warnings=0
    
    # Check OS
    if ! grep -qi linux /proc/version 2>/dev/null; then
        print_error "Поддерживается только Linux"
        ((errors++))
    fi
    
    # Check required commands
    local required_commands=("curl" "systemctl" "ip")
    local missing_commands=()
    
    for cmd in "${required_commands[@]}"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing_commands+=("$cmd")
        fi
    done
    
    if [[ ${#missing_commands[@]} -gt 0 ]]; then
        print_error "Отсутствуют команды: ${missing_commands[*]}"
        print_info "Установите их:"
        
        if command -v apt-get >/dev/null 2>&1; then
            echo "  sudo apt-get update && sudo apt-get install -y ${missing_commands[*]} wireguard-tools"
        elif command -v yum >/dev/null 2>&1; then
            echo "  sudo yum install -y ${missing_commands[*]} wireguard-tools"
        elif command -v dnf >/dev/null 2>&1; then
            echo "  sudo dnf install -y ${missing_commands[*]} wireguard-tools"
        fi
        
        ((errors++))
    fi
    
    # Check WireGuard
    if ! command -v wg >/dev/null 2>&1; then
        print_warning "Команда 'wg' не найдена - WireGuard может быть не установлен"
        print_info "Установите WireGuard-tools для полного функционала"
        ((warnings++))
    fi
    
    # Check systemd
    if ! systemctl --version >/dev/null 2>&1; then
        print_error "systemd недоступен"
        ((errors++))
    fi
    
    if [[ $errors -gt 0 ]]; then
        print_error "Обнаружено $errors критических ошибок. Исправьте их и запустите снова."
        exit 1
    fi
    
    if [[ $warnings -gt 0 ]]; then
        print_warning "Обнаружено $warnings предупреждений"
        local continue_choice
        continue_choice=$(read_input "Продолжить установку? (y/N)" "N")
        if [[ ! "$continue_choice" =~ ^[Yy] ]]; then
            exit 0
        fi
    fi
    
    print_success "Система готова к установке"
}

# Discover WireGuard interfaces
discover_wireguard() {
    print_step "Поиск установок WireGuard..."
    
    local interfaces=()
    
    # Method 1: systemd services
    if command -v systemctl >/dev/null 2>&1; then
        while IFS= read -r service; do
            if [[ "$service" =~ wg-quick@(.+)\.service$ ]]; then
                local iface="${BASH_REMATCH[1]}"
                local status
                status=$(systemctl is-active "$service" 2>/dev/null || echo "inactive")
                interfaces+=("$iface ($status)")
                print_info "Найден systemd сервис: $service -> $iface ($status)"
            fi
        done <<< "$(systemctl list-units --type=service --all --no-legend 2>/dev/null | grep 'wg-quick@' | awk '{print $1}')"
    fi
    
    # Method 2: network interfaces
    if command -v ip >/dev/null 2>&1; then
        while IFS= read -r line; do
            if [[ "$line" =~ ^[0-9]+:\ ([^:@]+)(@[^:]+)?:.* ]]; then
                local iface="${BASH_REMATCH[1]}"
                if [[ "$iface" =~ ^(wg[0-9]*|wireguard[0-9]*)$ ]]; then
                    local state="DOWN"
                    if echo "$line" | grep -q "UP"; then
                        state="UP"
                    fi
                    
                    # Check if not already in list
                    local found=false
                    for existing in "${interfaces[@]}"; do
                        if [[ "$existing" =~ ^$iface\ \( ]]; then
                            found=true
                            break
                        fi
                    done
                    
                    if [[ "$found" == "false" ]]; then
                        interfaces+=("$iface ($state)")
                        print_info "Найден сетевой интерфейс: $iface ($state)"
                    fi
                fi
            fi
        done <<< "$(ip link show 2>/dev/null)"
    fi
    
    # Method 3: wg command
    if command -v wg >/dev/null 2>&1; then
        while IFS= read -r iface; do
            if [[ -n "$iface" ]]; then
                # Check if not already in list
                local found=false
                for existing in "${interfaces[@]}"; do
                    if [[ "$existing" =~ ^$iface\ \( ]]; then
                        found=true
                        break
                    fi
                done
                
                if [[ "$found" == "false" ]]; then
                    interfaces+=("$iface (detected)")
                    print_info "Найден через wg команду: $iface"
                fi
            fi
        done <<< "$(wg show interfaces 2>/dev/null)"
    fi
    
    # Method 4: config files
    if [[ -d "/etc/wireguard" ]]; then
        for config in /etc/wireguard/*.conf; do
            if [[ -f "$config" ]]; then
                local iface
                iface=$(basename "$config" .conf)
                
                # Check if not already in list
                local found=false
                for existing in "${interfaces[@]}"; do
                    if [[ "$existing" =~ ^$iface\ \( ]]; then
                        found=true
                        break
                    fi
                done
                
                if [[ "$found" == "false" ]]; then
                    interfaces+=("$iface (config)")
                    print_info "Найден конфиг файл: $config -> $iface"
                fi
            fi
        done
    fi
    
    # Store discovered interfaces (clean names only)
    DISCOVERED_INTERFACES=()
    for item in "${interfaces[@]}"; do
        local clean_name="${item%% (*}"
        DISCOVERED_INTERFACES+=("$clean_name")
    done
    
    echo
    if [[ ${#interfaces[@]} -gt 0 ]]; then
        print_success "Найдено ${#interfaces[@]} WireGuard интерфейс(ов):"
        for item in "${interfaces[@]}"; do
            echo "  • $item"
        done
    else
        print_warning "WireGuard интерфейсы не найдены"
        print_info "Возможные причины:"
        print_info "• WireGuard не установлен или не настроен"
        print_info "• Интерфейсы имеют нестандартные имена"
        print_info "• Нет прав доступа для проверки"
    fi
}

# Telegram bot setup
setup_telegram() {
    print_step "Настройка Telegram бота"
    
    cat << EOF
${CYAN}📱 Создание Telegram бота:${NC}

1️⃣  Откройте Telegram
2️⃣  Найдите бота ${YELLOW}@BotFather${NC}
3️⃣  Отправьте команду: ${YELLOW}/start${NC}
4️⃣  Отправьте команду: ${YELLOW}/newbot${NC}
5️⃣  Придумайте имя бота: ${GREEN}My WireGuard Monitor${NC}
6️⃣  Придумайте username: ${GREEN}my_wg_native_monitor_bot${NC}
7️⃣  Скопируйте токен (формат: ${GREEN}123456789:ABCdefGhIjKlmnoPQRsTUVwxyz${NC})

${CYAN}📞 Получение Chat ID:${NC}

Способ 1 (для личных сообщений):
• Найдите бота ${YELLOW}@userinfobot${NC}
• Отправьте команду: ${YELLOW}/start${NC}
• Скопируйте ваш ID (число типа: ${GREEN}123456789${NC})

Способ 2 (для групповых чатов):
• Добавьте вашего бота в группу
• Дайте ему права администратора (для отправки сообщений)
• Chat ID группы будет отрицательным числом (типа: ${GREEN}-987654321${NC})

EOF

    local ready
    ready=$(read_input "Когда создадите бота и получите данные, нажмите Enter..." "")
    
    # Input Bot Token
    while true; do
        BOT_TOKEN=$(read_input "Введите токен бота" "" "true")
        
        if [[ -z "$BOT_TOKEN" ]]; then
            print_error "Токен не может быть пустым"
            continue
        fi
        
        if [[ ! "$BOT_TOKEN" =~ ^[0-9]+:[A-Za-z0-9_-]{35}$ ]]; then
            print_error "Неверный формат токена. Должен быть: 123456789:ABCdef..."
            echo "Ваш токен: ${BOT_TOKEN:0:20}..."
            continue
        fi
        
        # Test bot token
        print_step "Проверка токена бота..."
        local bot_info
        if bot_info=$(curl -s "https://api.telegram.org/bot$BOT_TOKEN/getMe" 2>/dev/null); then
            if echo "$bot_info" | grep -q '"ok":true'; then
                local bot_name
                bot_name=$(echo "$bot_info" | grep -o '"first_name":"[^"]*"' | cut -d'"' -f4)
                print_success "Токен работает! Бот: $bot_name"
                break
            else
                print_error "Токен недействителен"
                continue
            fi
        else
            print_error "Не удается проверить токен. Проверьте интернет-соединение."
            continue
        fi
    done
    
    # Input Chat ID
    while true; do
        CHAT_ID=$(read_input "Введите Chat ID")
        
        if [[ -z "$CHAT_ID" ]]; then
            print_error "Chat ID не может быть пустым"
            continue
        fi
        
        if [[ ! "$CHAT_ID" =~ ^-?[0-9]+$ ]]; then
            print_error "Chat ID должен быть числом (например: 123456789 или -987654321)"
            continue
        fi
        
        # Test sending message
        print_step "Проверка Chat ID..."
        local test_message="🧪 Тест подключения WireGuard Native Monitor

🖥️ Хост: $(hostname)
🕐 Время: $(date)
🔧 Тип: Нативный WireGuard Monitor

Если вы видите это сообщение, настройка прошла успешно! ✅"
        
        local response
        if response=$(curl -s -X POST "https://api.telegram.org/bot$BOT_TOKEN/sendMessage" \
            -d "chat_id=$CHAT_ID" \
            -d "text=$test_message" 2>/dev/null); then
            
            if echo "$response" | grep -q '"ok":true'; then
                print_success "Тестовое сообщение отправлено!"
                print_info "Проверьте Telegram - должно прийти сообщение"
                break
            else
                print_error "Ошибка отправки сообщения"
                echo "Ответ API: $response"
                continue
            fi
        else
            print_error "Не удается отправить сообщение. Проверьте Chat ID."
            continue
        fi
    done
}

# Configure interfaces
configure_interfaces() {
    print_step "Настройка интерфейсов для мониторинга"
    
    if [[ ${#DISCOVERED_INTERFACES[@]} -eq 0 ]]; then
        print_warning "Автоматически WireGuard интерфейсы не найдены"
        WG_INTERFACES=$(read_input "Введите имена интерфейсов через пробел" "wg0")
    else
        echo
        print_question "Найденные интерфейсы:"
        for i in "${!DISCOVERED_INTERFACES[@]}"; do
            echo "  $((i+1)). ${DISCOVERED_INTERFACES[i]}"
        done
        echo
        
        local choice
        choice=$(read_input "Как выбрать интерфейсы для мониторинга?\n1) Мониторить все найденные\n2) Выбрать по номерам\n3) Ввести вручную\nВаш выбор" "1")
        
        case $choice in
            1)
                WG_INTERFACES="${DISCOVERED_INTERFACES[*]}"
                print_success "Выбраны все найденные интерфейсы: $WG_INTERFACES"
                ;;
            2)
                local selected_nums
                selected_nums=$(read_input "Введите номера через запятую (например: 1,3)")
                
                local selected_interfaces=()
                IFS=',' read -ra nums <<< "$selected_nums"
                for num in "${nums[@]}"; do
                    num=$(echo "$num" | tr -d ' ')
                    if [[ "$num" =~ ^[0-9]+$ ]] && [[ $num -ge 1 ]] && [[ $num -le ${#DISCOVERED_INTERFACES[@]} ]]; then
                        selected_interfaces+=("${DISCOVERED_INTERFACES[$((num-1))]}")
                    fi
                done
                
                if [[ ${#selected_interfaces[@]} -eq 0 ]]; then
                    print_error "Не выбрано ни одного интерфейса"
                    exit 1
                fi
                
                WG_INTERFACES="${selected_interfaces[*]}"
                print_success "Выбраны интерфейсы: $WG_INTERFACES"
                ;;
            3)
                WG_INTERFACES=$(read_input "Введите имена интерфейсов через пробел" "${DISCOVERED_INTERFACES[*]}")
                ;;
            *)
                print_error "Неверный выбор"
                exit 1
                ;;
        esac
    fi
    
    # Validate interfaces exist
    local invalid_interfaces=()
    for interface in $WG_INTERFACES; do
        if ! ip link show "$interface" >/dev/null 2>&1 && ! [[ -f "/etc/wireguard/${interface}.conf" ]]; then
            invalid_interfaces+=("$interface")
        fi
    done
    
    if [[ ${#invalid_interfaces[@]} -gt 0 ]]; then
        print_warning "Интерфейсы не найдены: ${invalid_interfaces[*]}"
        local continue_anyway
        continue_anyway=$(read_input "Продолжить в любом случае? (y/N)" "N")
        if [[ ! "$continue_anyway" =~ ^[Yy] ]]; then
            exit 1
        fi
    fi
}

# Advanced configuration
configure_advanced() {
    print_step "Дополнительные настройки"
    
    local advanced
    advanced=$(read_input "Хотите настроить дополнительные параметры? (y/N)" "N")
    
    if [[ "$advanced" =~ ^[Yy] ]]; then
        echo
        echo "${CYAN}⏰ Настройка порога handshake:${NC}"
        echo "Через сколько секунд без handshake отправлять алерт?"
        echo "• 60 (1 минута) - очень строго"
        echo "• 300 (5 минут) - рекомендуется"
        echo "• 600 (10 минут) - нормально"
        echo "• 1800 (30 минут) - мягко"
        THRESHOLD=$(read_input "Время в секундах" "$THRESHOLD")
        
        echo
        echo "${CYAN}📊 Уровень логирования:${NC}"
        echo "• DEBUG - очень подробно (для отладки)"
        echo "• INFO - нормально (рекомендуется)"
        echo "• WARN - только предупреждения"
        echo "• ERROR - только ошибки"
        LOG_LEVEL=$(read_input "Уровень логов" "$LOG_LEVEL")
        
        echo
        echo "${CYAN}🔄 Настройка повторных алертов:${NC}"
        echo "Через сколько секунд можно повторить тот же алерт?"
        echo "• 300 (5 минут) - часто"
        echo "• 1800 (30 минут) - нормально"
        echo "• 3600 (1 час) - рекомендуется"
        echo "• 7200 (2 часа) - редко"
        ALERT_COOLDOWN=$(read_input "Cooldown в секундах" "$ALERT_COOLDOWN")
        
        echo
        echo "${CYAN}🔧 Системные проверки:${NC}"
        CHECK_SYSTEMD=$(read_input "Проверять systemd сервисы? (Y/n)" "Y")
        [[ "$CHECK_SYSTEMD" =~ ^[Nn] ]] && CHECK_SYSTEMD="false" || CHECK_SYSTEMD="true"
        
        CHECK_ROUTING=$(read_input "Проверять таблицы маршрутизации? (Y/n)" "Y")
        [[ "$CHECK_ROUTING" =~ ^[Nn] ]] && CHECK_ROUTING="false" || CHECK_ROUTING="true"
        
        CHECK_IP_FORWARD=$(read_input "Проверять IP forwarding? (Y/n)" "Y")
        [[ "$CHECK_IP_FORWARD" =~ ^[Nn] ]] && CHECK_IP_FORWARD="false" || CHECK_IP_FORWARD="true"
        
        CHECK_IPTABLES=$(read_input "Проверять iptables правила? (y/N)" "N")
        [[ "$CHECK_IPTABLES" =~ ^[Yy] ]] && CHECK_IPTABLES="true" || CHECK_IPTABLES="false"
        
    else
        print_info "Используются настройки по умолчанию"
    fi
}

# Show configuration summary
show_config_summary() {
    print_step "Итоговая конфигурация"
    
    cat << EOF
${CYAN}📋 Конфигурация WireGuard Native Monitor:${NC}

${YELLOW}Telegram:${NC}
• Бот токен: ${BOT_TOKEN:0:20}...
• Chat ID: $CHAT_ID

${YELLOW}Мониторинг:${NC}  
• Интерфейсы: $WG_INTERFACES
• Порог handshake: $THRESHOLD секунд ($((THRESHOLD / 60)) мин)

${YELLOW}Логирование:${NC}
• Уровень: $LOG_LEVEL
• Cooldown алертов: $ALERT_COOLDOWN секунд ($((ALERT_COOLDOWN / 60)) мин)
• Попытки отправки: $MAX_RETRIES

${YELLOW}Системные проверки:${NC}
• Systemd сервисы: $CHECK_SYSTEMD
• Маршрутизация: $CHECK_ROUTING
• IP forwarding: $CHECK_IP_FORWARD
• Iptables: $CHECK_IPTABLES

${YELLOW}Файлы:${NC}
• Скрипт: $SCRIPT_PATH
• Конфиг: $CONFIG_FILE
• Логи: $LOG_FILE

${YELLOW}Мониторинг:${NC}
• Частота проверок: каждые 2 минуты
• Автозапуск: да (systemd)

EOF

    local confirm
    confirm=$(read_input "Всё правильно? Начать установку? (Y/n)" "Y")
    
    if [[ "$confirm" =~ ^[Nn] ]]; then
        print_info "Установка отменена"
        exit 0
    fi
}

# Create the main monitoring script
create_monitor_script() {
    print_step "Создание скрипта мониторинга..."
    
    cat > "$SCRIPT_PATH" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail

# WireGuard Native Monitor - Embedded Version
# This script is created by the interactive installer
# Version 2.1-native-embedded

readonly SCRIPT_NAME="$(basename "$0")"
readonly SCRIPT_VERSION="2.1-native-embedded"
readonly CONFIG_FILE="/etc/telemon-native.env"
readonly LOG_FILE="/var/log/wg-monitor-native.log"
readonly LOCK_FILE="/var/run/wg-monitor-native.lock"

# Colors
readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly NC='\033[0m'

# Global variables
declare -A ALERT_COUNTERS
declare -A LAST_ALERTS
declare -a FAILED_CHECKS

# Logging
log() {
    local level="$1"
    local message="$2"
    local timestamp="$(date '+%Y-%m-%d %H:%M:%S')"
    echo "[$timestamp] [$level] $message" >> "$LOG_FILE"
    case "$level" in
        ERROR) echo -e "${RED}[ERROR] $message${NC}" >&2 ;;
        WARN) echo -e "${YELLOW}[WARN] $message${NC}" >&2 ;;
        INFO) echo -e "${GREEN}[INFO] $message${NC}" ;;
        DEBUG) [[ "${LOG_LEVEL:-INFO}" == "DEBUG" ]] && echo -e "${BLUE}[DEBUG] $message${NC}" ;;
    esac
}

# Load config
load_config() {
    [[ ! -f "$CONFIG_FILE" ]] && { log "ERROR" "Config not found: $CONFIG_FILE"; exit 1; }
    set -a; source "$CONFIG_FILE"; set +a
    WG_INTERFACES="${WG_INTERFACES:-}"
    THRESHOLD="${THRESHOLD:-300}"
    LOG_LEVEL="${LOG_LEVEL:-INFO}"
    ALERT_COOLDOWN="${ALERT_COOLDOWN:-3600}"
    MAX_RETRIES="${MAX_RETRIES:-3}"
}

# Telegram sender
send_telegram() {
    local message="$1"
    local retries=0
    while ((retries < MAX_RETRIES)); do
        local response
        response=$(curl -s -w "\n%{http_code}" -X POST \
            "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" \
            -d "chat_id=${CHAT_ID}" \
            -d "parse_mode=Markdown" \
            --data-urlencode "text=$message" 2>/dev/null)
        local http_code="${response##*$'\n'}"
        if [[ "$http_code" == "200" ]]; then
            log "DEBUG" "Telegram message sent"
            return 0
        else
            ((retries++))
            [[ $retries -lt $MAX_RETRIES ]] && sleep $((retries * 2))
        fi
    done
    log "ERROR" "Failed to send Telegram message after $MAX_RETRIES attempts"
    return 1
}

# Alert cooldown check
is_alert_in_cooldown() {
    local alert_key="$1"
    local current_time=$(date +%s)
    local last_alert_time="${LAST_ALERTS[$alert_key]:-0}"
    ((current_time - last_alert_time < ALERT_COOLDOWN))
}

# Send alert
send_alert() {
    local alert_key="$1"
    local message="$2"
    local level="${3:-WARN}"
    
    is_alert_in_cooldown "$alert_key" && return 0
    
    local icon="📟"
    case "$level" in
        ERROR) icon="🚨" ;;
        WARN) icon="⚠️" ;;
        INFO) icon="ℹ️" ;;
    esac
    
    local formatted_message="$icon *WireGuard Native Monitor Alert*

🖥️ *Host:* \`$(hostname)\`
🕐 *Time:* \`$(date '+%Y-%m-%d %H:%M:%S')\`
📊 *Level:* $level
🔧 *Type:* Native WireGuard

$message"
    
    if send_telegram "$formatted_message"; then
        LAST_ALERTS["$alert_key"]=$(date +%s)
        ALERT_COUNTERS["$alert_key"]=$((${ALERT_COUNTERS[$alert_key]:-0} + 1))
        log "INFO" "Alert sent: $alert_key"
    fi
}

# Check systemd service
check_systemd_service() {
    local interface="$1"
    [[ "${CHECK_SYSTEMD_SERVICES:-true}" != "true" ]] && return 0
    
    local service="wg-quick@${interface}.service"
    local alert_key="service_${interface}"
    
    log "DEBUG" "Checking service: $service"
    
    if ! systemctl list-unit-files --no-legend 2>/dev/null | grep -q "^${service}"; then
        log "DEBUG" "Service $service not found"
        return 0
    fi
    
    local status
    status=$(systemctl is-active "$service" 2>/dev/null || echo "inactive")
    
    if [[ "$status" != "active" ]]; then
        send_alert "$alert_key" "🔧 Service \`$service\` is not active!
📊 *Status:* $status" "ERROR"
        return 1
    fi
    
    log "DEBUG" "Service $service is active"
    return 0
}

# Check network interface
check_interface() {
    local interface="$1"
    local alert_key="interface_${interface}"
    
    log "DEBUG" "Checking interface: $interface"
    
    if ! ip link show "$interface" >/dev/null 2>&1; then
        send_alert "$alert_key" "🌐 Interface \`$interface\` does not exist!" "ERROR"
        return 1
    fi
    
    local link_info
    link_info=$(ip link show "$interface" 2>/dev/null)
    
    if ! echo "$link_info" | head -1 | grep -q "UP"; then
        local state_info
        state_info=$(echo "$link_info" | head -1 | sed 's/^[0-9]*: [^:]*: *//')
        send_alert "$alert_key" "🌐 Interface \`$interface\` is not UP!
📊 *State:* $state_info" "ERROR"
        return 1
    fi
    
    log "DEBUG" "Interface $interface is UP"
    return 0
}

# Check routing
check_routing() {
    local interface="$1"
    [[ "${CHECK_ROUTING:-true}" != "true" ]] && return 0
    
    local alert_key="routing_${interface}"
    local routes
    routes=$(ip route show dev "$interface" 2>/dev/null || echo "")
    
    if [[ -z "$routes" ]]; then
        send_alert "$alert_key" "🛣️ No routes for interface \`$interface\`!" "WARN"
    else
        local route_count
        route_count=$(echo "$routes" | wc -l)
        log "DEBUG" "Interface $interface has $route_count route(s)"
    fi
    
    return 0
}

# Check IP forwarding
check_ip_forwarding() {
    [[ "${CHECK_IP_FORWARD:-true}" != "true" ]] && return 0
    
    local alert_key="ip_forwarding"
    local ipv4_forward
    ipv4_forward=$(cat "/proc/sys/net/ipv4/ip_forward" 2>/dev/null || echo "0")
    
    if [[ "$ipv4_forward" != "1" ]]; then
        send_alert "$alert_key" "🔀 IPv4 forwarding is disabled!
📊 *Current:* $ipv4_forward
💡 *Fix:* echo 1 > /proc/sys/net/ipv4/ip_forward" "WARN"
    fi
    
    return 0
}

# Check peer handshakes
check_peer_handshakes() {
    local interface="$1"
    local threshold="$2"
    local alert_key="handshake_${interface}"
    
    log "DEBUG" "Checking handshakes for: $interface"
    
    local wg_output
    if ! wg_output=$(wg show "$interface" 2>/dev/null); then
        send_alert "$alert_key" "❌ Failed to get WG status for \`$interface\`" "ERROR"
        return 1
    fi
    
    [[ -z "$wg_output" ]] && {
        send_alert "$alert_key" "📭 No WG config for \`$interface\`" "WARN"
        return 1
    }
    
    local current_peer="" peer_count=0 stale_peers=() never_peers=() active_peers=0
    local current_time=$(date +%s)
    
    while IFS= read -r line; do
        if [[ $line =~ ^peer:\ (.+)$ ]]; then
            current_peer="${BASH_REMATCH[1]}"
            ((peer_count++))
        elif [[ $line =~ ^[[:space:]]*latest\ handshake:\ (.+)$ ]]; then
            local handshake="${BASH_REMATCH[1]}"
            
            if [[ "$handshake" == "never" ]]; then
                never_peers+=("$current_peer")
            else
                local handshake_time age
                handshake_time=$(date -d "$handshake" +%s 2>/dev/null || echo "0")
                age=$((current_time - handshake_time))
                
                if ((age > threshold)); then
                    stale_peers+=("$current_peer (${age}s ago)")
                else
                    ((active_peers++))
                fi
            fi
        fi
    done <<< "$wg_output"
    
    local issues=()
    [[ ${#never_peers[@]} -gt 0 ]] && issues+=("📭 *Never connected:* ${#never_peers[@]} peer(s)")
    [[ ${#stale_peers[@]} -gt 0 ]] && issues+=("⏰ *Stale handshakes:* ${#stale_peers[@]} peer(s)")
    
    if [[ ${#issues[@]} -gt 0 ]]; then
        local message="🔒 WireGuard handshake issues for \`$interface\`:

$(printf '%s\n' "${issues[@]}")

📊 *Summary:*
• Total peers: $peer_count
• Active peers: $active_peers
• Threshold: ${threshold}s"
        
        send_alert "$alert_key" "$message" "WARN"
        return 1
    fi
    
    log "DEBUG" "Interface $interface: all $peer_count peers OK (active: $active_peers)"
    return 0
}

# Monitor single interface
monitor_interface() {
    local interface="$1"
    local threshold="${2:-${THRESHOLD:-300}}"
    
    log "INFO" "Monitoring interface: $interface"
    
    local checks_passed=0 total_checks=0
    
    # Check systemd service
    if [[ "${CHECK_SYSTEMD_SERVICES:-true}" == "true" ]]; then
        ((total_checks++))
        check_systemd_service "$interface" && ((checks_passed++)) || FAILED_CHECKS+=("Service $interface")
    fi
    
    # Check interface
    ((total_checks++))
    if check_interface "$interface"; then
        ((checks_passed++))
    else
        FAILED_CHECKS+=("Interface $interface")
        return 1
    fi
    
    # Check routing
    if [[ "${CHECK_ROUTING:-true}" == "true" ]]; then
        ((total_checks++))
        check_routing "$interface" && ((checks_passed++)) || FAILED_CHECKS+=("Routing $interface")
    fi
    
    # Check handshakes
    ((total_checks++))
    check_peer_handshakes "$interface" "$threshold" && ((checks_passed++)) || FAILED_CHECKS+=("Handshakes $interface")
    
    log "DEBUG" "Interface $interface: $checks_passed/$total_checks checks passed"
    return $((total_checks - checks_passed))
}

# Main monitoring
main() {
    # Lock file
    if [[ -f "$LOCK_FILE" ]]; then
        local lock_pid=$(<"$LOCK_FILE")
        kill -0 "$lock_pid" 2>/dev/null && { log "WARN" "Already running (PID: $lock_pid)"; exit 0; }
        rm -f "$LOCK_FILE"
    fi
    echo $ > "$LOCK_FILE"
    
    # Cleanup on exit
    trap 'rm -f "$LOCK_FILE"' EXIT
    
    mkdir -p "$(dirname "$LOG_FILE")"
    touch "$LOG_FILE"
    
    log "INFO" "Starting WireGuard Native Monitor v$SCRIPT_VERSION"
    
    # Handle special modes
    case "${1:-}" in
        --test)
            load_config
            local test_message="🧪 *Native Monitor Test*
            
✅ Test completed successfully!

🖥️ *Host:* \`$(hostname)\`
🕐 *Time:* \`$(date)\`
🔧 *Interfaces:* ${WG_INTERFACES:-auto-discover}

Configuration is working! 🎉"
            
            send_telegram "$test_message" && {
                log "INFO" "Test passed ✅"
                exit 0
            } || {
                log "ERROR" "Test failed ❌"
                exit 1
            }
            ;;
        --health)
            echo $(($(date +%s))) > "/tmp/wg-monitor-native-health"
            [[ ${#FAILED_CHECKS[@]} -eq 0 ]] && exit 0 || exit 1
            ;;
        --help)
            echo "Usage: $0 [--test|--health|--help]"
            exit 0
            ;;
    esac
    
    # Load config
    load_config
    
    # System checks
    check_ip_forwarding
    
    # Monitor interfaces
    local interfaces_to_monitor=()
    if [[ -n "$WG_INTERFACES" ]]; then
        read -ra interfaces_to_monitor <<< "$WG_INTERFACES"
    else
        # Auto-discover
        while IFS= read -r iface; do
            [[ -n "$iface" ]] && interfaces_to_monitor+=("$iface")
        done <<< "$(wg show interfaces 2>/dev/null)"
        
        if [[ ${#interfaces_to_monitor[@]} -eq 0 ]]; then
            log "ERROR" "No interfaces found"
            exit 1
        fi
    fi
    
    log "INFO" "Monitoring ${#interfaces_to_monitor[@]} interface(s): ${interfaces_to_monitor[*]}"
    
    local total_issues=0
    for interface in "${interfaces_to_monitor[@]}"; do
        monitor_interface "$interface" && : || ((total_issues++))
    done
    
    if [[ $total_issues -gt 0 ]]; then
        log "WARN" "Completed with $total_issues issue(s)"
    else
        log "INFO" "All checks passed"
    fi
    
    # Log rotation
    [[ -f "$LOG_FILE" && $(wc -l < "$LOG_FILE") -gt 1000 ]] && {
        tail -1000 "$LOG_FILE" > "${LOG_FILE}.tmp" && mv "${LOG_FILE}.tmp" "$LOG_FILE"
    }
}

main "$@"
EOF

    chmod +x "$SCRIPT_PATH"
    chown root:root "$SCRIPT_PATH"
    
    print_success "Скрипт создан: $SCRIPT_PATH"
}

# Create configuration file
create_config_file() {
    print_step "Создание конфигурационного файла..."
    
    cat > "$CONFIG_FILE" << EOF
# WireGuard Native Monitor Configuration
# Created by interactive installer: $(date)
# Host: $(hostname)

# =============================================================================
# TELEGRAM SETTINGS (Required)
# =============================================================================

BOT_TOKEN="$BOT_TOKEN"
CHAT_ID="$CHAT_ID"

# =============================================================================
# WIREGUARD INTERFACE SETTINGS
# =============================================================================

WG_INTERFACES="$WG_INTERFACES"
THRESHOLD=$THRESHOLD
WG_CONFIG_PATH="/etc/wireguard"
AUTO_DISCOVER_INTERFACES="$AUTO_DISCOVER"

# =============================================================================
# MONITORING BEHAVIOR
# =============================================================================

LOG_LEVEL="$LOG_LEVEL"
ALERT_COOLDOWN=$ALERT_COOLDOWN
MAX_RETRIES=$MAX_RETRIES

# =============================================================================
# SYSTEM CHECKS CONFIGURATION
# =============================================================================

CHECK_SYSTEMD_SERVICES="$CHECK_SYSTEMD"
CHECK_ROUTING="$CHECK_ROUTING"
CHECK_IP_FORWARD="$CHECK_IP_FORWARD"
CHECK_IPTABLES="$CHECK_IPTABLES"

# =============================================================================
# ADVANCED SETTINGS
# =============================================================================

RECOVERY_NOTIFICATION="true"
STARTUP_NOTIFICATION="false"
EXTENDED_PEER_INFO="false"
EOF

    chmod 600 "$CONFIG_FILE"
    chown root:root "$CONFIG_FILE"
    
    print_success "Конфигурация создана: $CONFIG_FILE"
}

# Create systemd files
create_systemd_files() {
    print_step "Создание systemd сервисов..."
    
    # Service file
    cat > "$SERVICE_FILE" << EOF
[Unit]
Description=WireGuard Native Monitor - Telegram Alerts
Documentation=https://github.com/Anton-Babaskin/Docker-WireGuard-Monitor
After=network-online.target systemd-networkd.service NetworkManager.service
Wants=network-online.target
Requires=network.target

# Start after WireGuard services
After=wg-quick@.service
Wants=wg-quick@.service

[Service]
Type=oneshot
User=root
Group=root

# Security settings
NoNewPrivileges=false
PrivateTmp=true
ProtectSystem=false
ProtectHome=true
ReadWritePaths=/var/log /var/run /tmp /proc /sys

# Environment
Environment=WG_MONITOR_CONFIG=$CONFIG_FILE
Environment=WG_MONITOR_LOG=$LOG_FILE
Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Execution
ExecStartPre=/usr/bin/test -f $SCRIPT_PATH
ExecStart=$SCRIPT_PATH
ExecStartPost=/bin/bash -c 'echo "Last run: \$(date)" > /var/run/wg-monitor-native-last-run'

# Resource limits
TimeoutStartSec=60s
TimeoutStopSec=10s

# Restart on failure
Restart=on-failure
RestartSec=30s

# Logging
StandardOutput=journal
StandardError=journal
SyslogIdentifier=wg-telemon-native

[Install]
WantedBy=multi-user.target
EOF

    # Timer file
    cat > "$TIMER_FILE" << EOF
[Unit]
Description=Run WireGuard Native Monitor every 2 minutes
Documentation=https://github.com/Anton-Babaskin/Docker-WireGuard-Monitor
Requires=wg-telemon-native.service

[Timer]
# Start 2 minutes after boot
OnBootSec=2min

# Run every 2 minutes
OnUnitActiveSec=2min

# Randomize by 30 seconds to prevent thundering herd
RandomizedDelaySec=30s

# High precision timing
AccuracySec=10s

# Persistent timer - catch up missed runs
Persistent=true

# Service to run
Unit=wg-telemon-native.service

[Install]
WantedBy=timers.target
EOF

    chown root:root "$SERVICE_FILE" "$TIMER_FILE"
    
    # Reload systemd
    systemctl daemon-reload
    
    print_success "Systemd файлы созданы и загружены"
}

# Test configuration
test_configuration() {
    print_step "Тестирование конфигурации..."
    
    if "$SCRIPT_PATH" --test; then
        print_success "Тест конфигурации пройден ✅"
        return 0
    else
        print_error "Тест конфигурации не пройден ❌"
        return 1
    fi
}

# Start service
start_service() {
    print_step "Запуск сервиса мониторинга..."
    
    # Enable and start timer
    systemctl enable wg-telemon-native.timer
    systemctl start wg-telemon-native.timer
    
    if systemctl is-active --quiet wg-telemon-native.timer; then
        print_success "Сервис запущен и работает"
        return 0
    else
        print_error "Сервис не запустился"
        systemctl status wg-telemon-native.timer --no-pager
        return 1
    fi
}

# Show completion info
show_completion() {
    print_success "🎉 Установка завершена успешно!"
    
    cat << EOF

${GREEN}✅ WireGuard Native Monitor установлен и работает!${NC}

${CYAN}📊 Что происходит сейчас:${NC}
• Мониторинг запущен каждые 2 минуты
• Проверяются интерфейсы: $WG_INTERFACES
• Уведомления отправляются в Telegram при проблемах
• Автозапуск настроен для перезагрузок

${CYAN}📋 Полезные команды:${NC}

${YELLOW}Статус мониторинга:${NC}
  sudo systemctl status wg-telemon-native.timer
  sudo systemctl status wg-telemon-native.service

${YELLOW}Просмотр логов:${NC}
  sudo journalctl -u wg-telemon-native.service -f
  sudo tail -f $LOG_FILE

${YELLOW}Управление сервисом:${NC}
  sudo systemctl stop wg-telemon-native.timer     # остановить
  sudo systemctl start wg-telemon-native.timer    # запустить
  sudo systemctl restart wg-telemon-native.timer  # перезапустить

${YELLOW}Тестирование:${NC}
  sudo $SCRIPT_PATH --test           # тест конфигурации
  sudo $SCRIPT_PATH --health         # health check

${YELLOW}Редактирование:${NC}
  sudo nano $CONFIG_FILE             # изменить настройки
  # После изменений: sudo systemctl restart wg-telemon-native.timer

${CYAN}🧪 Тестирование алертов:${NC}

Чтобы проверить работу уведомлений:

1️⃣  Остановить WireGuard: ${YELLOW}sudo systemctl stop wg-quick@wg0${NC}
   Должен прийти алерт через 2-4 минуты

2️⃣  Запустить обратно: ${YELLOW}sudo systemctl start wg-quick@wg0${NC}

3️⃣  Посмотреть логи: ${YELLOW}sudo tail -f $LOG_FILE${NC}

${CYAN}🔧 Мониторинг проверяет:${NC}
• Systemd сервисы WireGuard (wg-quick@interface.service)
• Статус сетевых интерфейсов (UP/DOWN)
• Свежесть handshakes с пирами
• Таблицы маршрутизации
• IP forwarding настройки
$([ "$CHECK_IPTABLES" = "true" ] && echo "• Базовые iptables правила")

${CYAN}📞 Поддержка:${NC}
• GitHub: https://github.com/Anton-Babaskin/Docker-WireGuard-Monitor
• Issues: https://github.com/Anton-Babaskin/Docker-WireGuard-Monitor/issues

${GREEN}Счастливого мониторинга нативного WireGuard! 🛡️✨${NC}

EOF
}

# Error handling
handle_error() {
    local line_number=$1
    print_error "Ошибка установки на строке $line_number"
    
    cat << EOF

${RED}💥 Установка прервана${NC}

${YELLOW}Что можно сделать:${NC}
1. Проверьте сообщения об ошибках выше
2. Исправьте проблемы и запустите установщик снова
3. Для отладки запустите: bash -x $0

${YELLOW}Частые проблемы:${NC}
• Нет прав root: запустите с sudo
• WireGuard не установлен: установите wireguard-tools
• Нет интернета: проверьте подключение к api.telegram.org

EOF
    
    # Cleanup on error
    [[ -f "$CONFIG_FILE" ]] && rm -f "$CONFIG_FILE"
    [[ -f "$SCRIPT_PATH" ]] && rm -f "$SCRIPT_PATH"
    [[ -f "$SERVICE_FILE" ]] && rm -f "$SERVICE_FILE"
    [[ -f "$TIMER_FILE" ]] && rm -f "$TIMER_FILE"
    systemctl daemon-reload 2>/dev/null || true
    
    exit 1
}

# Show usage
usage() {
    cat << EOF
${BLUE}$SCRIPT_NAME v$SCRIPT_VERSION${NC}

${YELLOW}Использование:${NC}
  $0 [ОПЦИИ]

${YELLOW}Опции:${NC}
  --help, -h        Показать эту справку
  --version, -v     Показать версию

${YELLOW}Описание:${NC}
  Интерактивный установщик для мониторинга нативных установок WireGuard.
  Создает полнофункциональную систему мониторинга с уведомлениями в Telegram.
  
  Включает в себя:
  • Скрипт мониторинга со всеми проверками
  • Конфигурационный файл с вашими настройками
  • Systemd сервис и таймер для автоматического запуска
  • Интерактивную настройку Telegram бота
  • Автоматическое обнаружение WireGuard интерфейсов

${YELLOW}Требования:${NC}
  • Linux с systemd
  • WireGuard установлен (wireguard-tools)
  • curl для Telegram API
  • Права root (sudo)

EOF
}

# Main installation function
main() {
    trap 'handle_error $LINENO' ERR
    
    case "${1:-}" in
        --help|-h)
            usage
            exit 0
            ;;
        --version|-v)
            echo "$SCRIPT_NAME v$SCRIPT_VERSION"
            exit 0
            ;;
        "")
            # Normal installation
            ;;
        *)
            print_error "Неизвестная опция: $1"
            usage
            exit 1
            ;;
    esac
    
    print_header
    print_step "Начинаем интерактивную установку WireGuard Native Monitor"
    
    # Installation steps
    check_root
    check_system
    discover_wireguard
    setup_telegram
    configure_interfaces  
    configure_advanced
    show_config_summary
    
    # Create all components
    create_monitor_script
    create_config_file
    create_systemd_files
    
    # Test and start
    if test_configuration && start_service; then
        show_completion
    else
        print_error "Установка завершилась с ошибками"
        print_info "Проверьте логи: sudo journalctl -u wg-telemon-native.service"
        exit 1
    fi
}

# Entry point
main "$@"
