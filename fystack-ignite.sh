#!/bin/bash

# ==================================================================================
# Complete Setup and Startup Script
# 
# This script orchestrates the entire setup and startup process:
# 1. Run setup-nodes.sh to generate MPCIUM node configurations
# 2. Start docker-compose.yaml services
# 3. Restart apex service with updated configuration
# 
# SECURITY: This script includes comprehensive sensitive data masking to prevent
# exposure of encryption keys, passwords, API keys, and other sensitive information
# in logs and output. All sensitive data is masked with "***MASKED***" before
# being displayed or logged.
# ==================================================================================

set -e  # Exit on any error

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Script directory and paths
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETUP_SCRIPT="$SCRIPT_DIR/setup-nodes.sh"
DOCKER_COMPOSE_FILE="$SCRIPT_DIR/docker-compose.yaml"

# Configuration
WAIT_FOR_SERVICES=${WAIT_FOR_SERVICES:-5}   # Time to wait for services to start
MPCIUM_READY_TIMEOUT=${MPCIUM_READY_TIMEOUT:-600}   # Seconds to wait for MPCIUM nodes to be ready
APEX_URL="http://localhost:8150/health"
declare -a MPCIUM_NODE_INDEXES=()

# Sensitive data masking function
mask_sensitive_data() {
    local text="$1"
    
    # Mask badger passwords (32 character strings)
    text=$(echo "$text" | sed 's/badger_password: "[^"]*"/badger_password: "***MASKED***"/g')
    text=$(echo "$text" | sed 's/Generated BadgerDB password: [^[:space:]]*/Generated BadgerDB password: ***MASKED***/g')
    text=$(echo "$text" | sed 's/Password: [^[:space:]]*/Password: ***MASKED***/g')
    
    # Mask encryption keys (32 character hex strings)
    text=$(echo "$text" | sed 's/encryption_key: [a-f0-9]\{32\}/encryption_key: ***MASKED***/g')
    text=$(echo "$text" | sed 's/Found encryption key: [a-f0-9]\{32\}/Found encryption key: ***MASKED***/g')
    text=$(echo "$text" | sed 's/ENCRYPTION_KEY=[a-f0-9]\{32\}/ENCRYPTION_KEY=***MASKED***/g')
    
    # Mask event initiator public keys (64 character hex strings)
    text=$(echo "$text" | sed 's/event_initiator_pubkey: "[a-f0-9]\{64\}"/event_initiator_pubkey: "***MASKED***"/g')
    text=$(echo "$text" | sed 's/Event initiator public key: [a-f0-9]\{64\}/Event initiator public key: ***MASKED***/g')
    
    # Mask event initiator private keys (64 character hex strings)
    text=$(echo "$text" | sed 's/event_initiator_pk_raw: "[a-f0-9]\{64\}"/event_initiator_pk_raw: "***MASKED***"/g')
    text=$(echo "$text" | sed 's/Event initiator private key length: [0-9]* characters/Event initiator private key length: ***MASKED*** characters/g')
    
    # Mask JWT secrets
    text=$(echo "$text" | sed 's/jwt_secret: [a-f0-9]\{32\}/jwt_secret: ***MASKED***/g')
    
    # Mask API keys and secrets
    text=$(echo "$text" | sed 's/api_key: "[^"]*"/api_key: "***MASKED***"/g')
    text=$(echo "$text" | sed 's/api_secret: "[^"]*"/api_secret: "***MASKED***"/g')
    text=$(echo "$text" | sed 's/client_secret: "[^"]*"/client_secret: "***MASKED***"/g')
    
    # Mask database passwords
    text=$(echo "$text" | sed 's/password: "[^"]*"/password: "***MASKED***"/g')
    
    # Mask Redis passwords
    text=$(echo "$text" | sed 's/redis_password: "[^"]*"/redis_password: "***MASKED***"/g')
    
    # Mask private keys in general (64 character hex strings)
    text=$(echo "$text" | sed 's/private_key: "[a-f0-9]\{64\}"/private_key: "***MASKED***"/g')

    # Mask integrity signer keys (64 character hex strings for ed25519 seeds)
    text=$(echo "$text" | sed 's/Generated integrity signer.*key.*/Generated integrity signer key: ***MASKED***/g')
    text=$(echo "$text" | sed 's/Integrity signer key.*:/Integrity signer key: ***MASKED***/g')

    # Mask peer IDs (if they contain sensitive information)
    text=$(echo "$text" | sed 's/peer_id: "[^"]*"/peer_id: "***MASKED***"/g')

    echo "$text"
}

# Logging functions with sensitive data masking
log_info() {
    local masked_message=$(mask_sensitive_data "$1")
    echo -e "${BLUE}[INFO]${NC} $masked_message"
}

log_success() {
    local masked_message=$(mask_sensitive_data "$1")
    echo -e "${GREEN}[SUCCESS]${NC} $masked_message"
}

log_warning() {
    local masked_message=$(mask_sensitive_data "$1")
    echo -e "${YELLOW}[WARNING]${NC} $masked_message"
}

log_error() {
    local masked_message=$(mask_sensitive_data "$1")
    echo -e "${RED}[ERROR]${NC} $masked_message"
}

# Function to mask sensitive data in command output
mask_output() {
    local output="$1"
    mask_sensitive_data "$output"
}

# Generic function to execute commands with masking and error handling
execute_command() {
    local description="$1"
    local command="$2"
    local success_message="$3"
    local error_message="$4"
    
    log_info "$description"
    local output=$($command 2>&1)
    local exit_code=$?
    
    # Mask any sensitive data in the output before logging
    local masked_output=$(mask_output "$output")
    if [ -n "$masked_output" ]; then
        echo "$masked_output"
    fi
    
    if [ $exit_code -eq 0 ]; then
        log_success "$success_message"
    else
        log_error "$error_message (exit code: $exit_code)"
        exit 1
    fi
}

# Function to check if a service is running
check_service_running() {
    local service_name="$1"
    local success_message="$2"
    local warning_message="$3"
    
    if docker ps --format "table {{.Names}}" | grep -q "$service_name"; then
        log_success "$success_message"
    else
        log_warning "$warning_message"
    fi
}

# Function to check if a service has completed (for one-time jobs)
check_service_completed() {
    local service_name="$1"
    local success_message="$2"
    local warning_message="$3"
    
    if docker ps -a --format "table {{.Names}}" | grep -q "$service_name"; then
        local exit_code=$(docker inspect "$service_name" --format='{{.State.ExitCode}}' 2>/dev/null || echo "1")
        if [ "$exit_code" = "0" ]; then
            log_success "$success_message"
        else
            log_warning "$warning_message (exit code: $exit_code)"
        fi
    else
        log_warning "$service_name service not found"
    fi
}

# Function to make script executable if needed
make_executable() {
    local script_path="$1"
    local script_name="$2"
    
    if [ ! -x "$script_path" ]; then
        log_warning "Making $script_name executable..."
        chmod +x "$script_path"
    fi
}

discover_mpcium_nodes() {
    local nodes_dir="$SCRIPT_DIR/node-configs"
    
    if [ ! -d "$nodes_dir" ]; then
        log_error "node-configs directory not found at: $nodes_dir"
        exit 1
    fi
    
    local dirs=()
    while IFS= read -r dir; do
        dirs+=("$dir")
    done < <(find "$nodes_dir" -maxdepth 1 -type d -name 'node*' -print | sort -t 'e' -k2 -n)
    
    if [ ${#dirs[@]} -eq 0 ]; then
        log_error "No MPCIUM node directories found in $nodes_dir"
        exit 1
    fi
    
    for dir in "${dirs[@]}"; do
        local base_name
        base_name=$(basename "$dir")
        local index="${base_name#node}"
        if [[ "$index" =~ ^[0-9]+$ ]]; then
            echo "$index"
        fi
    done
}

show_service_logs() {
    local service="$1"
    local logs
    
    logs="$( (cd "$SCRIPT_DIR" && docker compose logs --tail=50 "$service" 2>&1) || true )"
    
    if [ -n "$logs" ]; then
        log_info "Recent logs for $service:"
        mask_output "$logs"
    else
        log_warning "No logs available for $service"
    fi
}

check_mpcium_node() {
    local index="$1"
    local container_name="mpcium-node$index"
    local service_name="mpcium$index"
    
    if docker ps --format "{{.Names}}" | grep -qw "$container_name"; then
        log_success "$container_name is running"
        return 0
    fi
    
    local status exit_code
    status=$(docker inspect "$container_name" --format='{{.State.Status}}' 2>/dev/null || echo "unknown")
    exit_code=$(docker inspect "$container_name" --format='{{.State.ExitCode}}' 2>/dev/null || echo "unknown")
    
    log_error "$container_name failed to start (status: $status, exit code: $exit_code)"
    show_service_logs "$service_name"
    
    return 1
}

print_banner() {
    echo -e "${BLUE}"
    echo "╔══════════════════════════════════════════════════════════════════════════════════╗"
    echo "║                        Complete Setup and Startup Script                          ║"
    echo "║                                                                                  ║"
    echo "║  This script orchestrates the entire setup and startup process:                 ║"
    echo "║  1. Generate MPCIUM node configurations                                          ║"
    echo "║  2. Start Docker Compose services                                                ║"
    echo "║  3. Start MPCIUM nodes (peers auto-registered on startup)                         ║"
    echo "╚══════════════════════════════════════════════════════════════════════════════════╝"
    echo -e "${NC}"
    echo
}

check_prerequisites() {
    log_info "Checking prerequisites..."
    
    # Check if required scripts exist
    local required_files=(
        "$SETUP_SCRIPT:setup-nodes.sh"
        "$DOCKER_COMPOSE_FILE:docker-compose.yaml"
        "$SCRIPT_DIR/config.yaml:config.yaml (copy it from config.yaml.template)"
        "$SCRIPT_DIR/config.indexer.yaml:config.indexer.yaml (copy it from config.indexer.yaml.template)"
    )
    
    for file_info in "${required_files[@]}"; do
        local file_path="${file_info%:*}"
        local file_name="${file_info#*:}"
        if [ ! -f "$file_path" ]; then
            log_error "$file_name not found at: $file_path"
            exit 1
        fi
    done
    
    # Check if required tools are available
    for tool in docker jq curl; do
        if ! command -v $tool &> /dev/null; then
            log_error "$tool is required but not installed or not in PATH."
            exit 1
        fi
    done
    
    # Check if docker compose is available
    if ! docker compose version &> /dev/null; then
        log_error "docker compose is required but not available. Please install Docker Compose v2."
        exit 1
    fi
    
    # Make scripts executable
    make_executable "$SETUP_SCRIPT" "setup-nodes.sh"
    
    log_success "Prerequisites check passed"
}

# Older versions kept this data in unnamed volumes, which `docker compose down` detaches.
# Copy it into the named volume once. The old volume is left in place.
move_to_named_volume() {
    local container="$1" path="$2" volume="$3" required_dir="$4"
    local project old_volume image target

    old_volume=$(docker inspect "$container" --format '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}} {{.Destination}}{{"\n"}}{{end}}{{end}}' 2>/dev/null | awk -v p="$path" 'index($2, p) == 1 {print $1; exit}') || true
    project=$(docker compose config --format json | jq -r .name)
    target="${project}_${volume}"
    if [ -z "$old_volume" ] || [ "$old_volume" = "$target" ]; then
        return 0
    fi

    image=$(docker inspect "$container" --format '{{.Image}}')
    if ! docker run --rm --user 0 --entrypoint sh -v "$old_volume:/from:ro" "$image" -c "[ -d /from/$required_dir ]"; then
        log_error "$container has data from another version, which cannot be copied to $target. Nothing was changed."
        log_error "See the upgrade notes in CHANGELOG.md."
        exit 1
    fi
    if docker volume inspect "$target" > /dev/null 2>&1; then
        log_error "$container still uses the old volume $old_volume, but $target already exists. Nothing was changed."
        log_error "If an earlier copy was interrupted, run 'docker volume rm $target' and start again."
        exit 1
    fi

    log_info "Copying the data of $container to the volume $target..."
    docker compose stop
    docker volume create --label "com.docker.compose.project=$project" --label "com.docker.compose.volume=$volume" "$target" > /dev/null
    if ! docker run --rm --user 0 --entrypoint sh -v "$old_volume:/from:ro" -v "$target:/to" "$image" -c "cp -a /from/. /to/"; then
        docker volume rm "$target" > /dev/null
        log_error "Could not copy the data of $container. The old volume $old_volume is unchanged."
        exit 1
    fi
    log_success "Copied. The old volume $old_volume is still there as a backup."
}

# Older versions kept the key shares inside the node containers, so recreating one deleted them.
move_key_shares_to_volume() {
    local index="$1"
    local container="mpcium-node$index"
    local path="/app/node$index" project volume image

    if ! docker inspect "$container" > /dev/null 2>&1; then
        return 0
    fi
    if docker inspect "$container" --format '{{range .Mounts}}{{.Destination}}{{"\n"}}{{end}}' | grep -qx "$path"; then
        return 0
    fi
    project=$(docker compose config --format json | jq -r .name)
    volume="${project}_mpcium-node$index-db"
    image=$(docker compose config --format json | jq -r '.services["mpcium-init"].image')

    log_info "Copying the key shares of $container to the volume $volume..."
    docker stop "$container" > /dev/null
    if ! (set -o pipefail; docker cp "$container:$path/." - | docker run --rm -i --user 0 --entrypoint sh -v "$volume:/to" "$image" -c "tar -xf - -C /to && [ -f /to/MANIFEST ]"); then
        log_error "Could not copy the key shares of $container. Do not remove or recreate this container: it holds the only copy."
        exit 1
    fi
    log_success "Copied the key shares of $container"
}

keep_existing_data() {
    cd "$SCRIPT_DIR"
    local index
    for index in $(docker ps -a --format '{{.Names}}' | sed -n 's/^mpcium-node\([0-9][0-9]*\)$/\1/p'); do
        move_key_shares_to_volume "$index"
    done
    move_to_named_volume postgres_fystack /var/lib/postgresql postgres-data 19/docker
    move_to_named_volume consul_fystack /consul/data consul-data raft
}

# New node configs come with a new password, and the old key shares cannot be opened with it.
keep_existing_node_configs() {
    cd "$SCRIPT_DIR"
    local project
    project=$(docker compose config --format json | jq -r .name)
    if ! docker volume inspect "${project}_mpcium-node0-db" > /dev/null 2>&1; then
        return 0
    fi
    if [ ! -f node-configs/node0/config.yaml ]; then
        log_error "Key shares from an earlier start exist, but node-configs/ is missing. Restore it from your backup."
        log_error "To delete all wallets and start over, run: docker compose down -v"
        exit 1
    fi
    if [ "$SKIP_SETUP" != "true" ]; then
        log_info "Key shares from an earlier start exist. Keeping node-configs/."
        SKIP_SETUP=true
    fi
}

run_setup_nodes() {
    log_info "Step 1: Generating MPCIUM node configurations..."
    
    cd "$SCRIPT_DIR"
    
    if [ -d "node-configs" ] && [ "$(ls -A node-configs 2>/dev/null)" ]; then
        log_warning "Existing node-configs directory found. Overwriting existing configurations."
    fi
    
    execute_command \
        "Running setup-nodes.sh..." \
        "$SETUP_SCRIPT" \
        "MPCIUM node configurations generated successfully" \
        "Failed to generate MPCIUM node configurations"
}

start_docker_services() {
    log_info "Step 2: Starting Docker Compose services (excluding MPCIUM nodes)..."

    cd "$SCRIPT_DIR"

    log_info "Starting infrastructure services with docker compose..."
    log_warning "This may take a few minutes if Docker images need to be pulled. Please wait..."

    local output
    output=$(docker compose up -d migrate apex postgres redis nats-server consul multichain-indexer fystack-ui-community 2>&1)
    local exit_code=$?

    local masked_output=$(mask_output "$output")
    if [ -n "$masked_output" ]; then
        echo "$masked_output"
    fi

    if [ $exit_code -eq 0 ]; then
        log_success "Infrastructure services started successfully"
    else
        log_error "Failed to start infrastructure services (exit code: $exit_code)"
        exit 1
    fi
    
    log_info "Waiting $WAIT_FOR_SERVICES seconds for services to initialize..."
    sleep "$WAIT_FOR_SERVICES"
    
    # Check if key services are running
    log_info "Checking service status..."
    
    check_service_running "apex" "apex service is running" "apex service is not running yet"
    check_service_running "consul" "consul service is running" "consul service is not running yet"
}

start_mpcium_nodes() {
    log_info "Step 3: Starting MPCIUM nodes (peers auto-registered via --peers flag)..."

    cd "$SCRIPT_DIR"

    MPCIUM_NODE_INDEXES=()
    while IFS= read -r line; do
        MPCIUM_NODE_INDEXES+=("$line")
    done < <(discover_mpcium_nodes)
    local mpcium_services=()
    for index in "${MPCIUM_NODE_INDEXES[@]}"; do
        mpcium_services+=("mpcium$index")
    done

    execute_command \
        "Starting MPCIUM nodes..." \
        "docker compose up -d ${mpcium_services[*]}" \
        "MPCIUM nodes started successfully" \
        "Failed to start MPCIUM nodes"

    log_info "Waiting for MPCIUM nodes to initialize..."
    sleep 10

    # Check MPCIUM nodes status with diagnostics
    local failed_nodes=0
    for index in "${MPCIUM_NODE_INDEXES[@]}"; do
        if ! check_mpcium_node "$index"; then
            failed_nodes=$((failed_nodes + 1))
        fi
    done

    if [ $failed_nodes -gt 0 ]; then
        log_error "$failed_nodes MPCIUM node(s) failed to start. See logs above for details."
        exit 1
    fi
}

restart_apex_service() {
    log_info "Step 4: Restarting apex service with updated configuration..."
    
    cd "$SCRIPT_DIR"
    
    execute_command \
        "Stopping apex service..." \
        "docker compose stop apex" \
        "Apex service stopped successfully" \
        "Failed to stop apex service"
    
    execute_command \
        "Starting apex service..." \
        "docker compose up -d apex" \
        "Apex service restarted successfully" \
        "Failed to restart apex service"
    
    log_info "Waiting for apex service to be healthy..."
    sleep 10
    
    # Check apex service status
    check_service_running "apex" "Apex service is running with updated configuration" "Apex service failed to start"
}

# New nodes spend a minute or more generating key material. A wallet created before they
# are ready is never completed.
wait_for_mpcium_ready() {
    log_info "Waiting for MPCIUM nodes to generate key material (can take a few minutes on first start)..."

    local deadline=$((SECONDS + MPCIUM_READY_TIMEOUT))
    local index container started_at
    for index in "${MPCIUM_NODE_INDEXES[@]}"; do
        container="mpcium-node$index"
        started_at=$(docker inspect "$container" --format='{{.State.StartedAt}}')
        until docker logs --since "$started_at" "$container" 2>&1 | grep "KeygenConsumer: All peers are ready" > /dev/null; do
            if [ $SECONDS -ge $deadline ]; then
                log_error "$container was not ready after $MPCIUM_READY_TIMEOUT seconds"
                show_service_logs "mpcium$index"
                exit 1
            fi
            sleep 2
        done
        log_success "$container is ready"
    done
}

wait_for_apex() {
    log_info "Waiting for the Apex API to respond..."

    local attempt
    for attempt in $(seq 1 30); do
        if curl -sf -o /dev/null --max-time 2 "$APEX_URL"; then
            log_success "Apex API is responding"
            return 0
        fi
        sleep 2
    done

    log_error "Apex API did not respond at $APEX_URL"
    show_service_logs "apex"
    exit 1
}

print_summary() {
    if [ ${#MPCIUM_NODE_INDEXES[@]} -eq 0 ]; then
        MPCIUM_NODE_INDEXES=()
        while IFS= read -r line; do
            MPCIUM_NODE_INDEXES+=("$line")
        done < <(discover_mpcium_nodes)
    fi
    
    echo
    echo -e "${GREEN}╔══════════════════════════════════════════════════════════════════════════════════╗${NC}"
    echo -e "${GREEN}║                            🎉 SETUP COMPLETE! 🎉                                 ║${NC}"
    echo -e "${GREEN}╚══════════════════════════════════════════════════════════════════════════════════╝${NC}"
    echo
    log_success "All services have been set up and started successfully!"
    echo
    log_info "📋 Summary of completed steps:"
    echo "  ✅ 1. MPCIUM node configurations generated"
    echo "  ✅ 2. Infrastructure services started"
    echo "  ✅ 3. MPCIUM nodes started with auto-peer registration (${#MPCIUM_NODE_INDEXES[@]} nodes)"
    echo
    log_info "🌐 Services available:"
    echo "  - Apex API: http://localhost:8150"
    echo "  - FyStack UI: http://localhost:8015"
    echo "  - Consul UI: http://localhost:8501"
    echo "  - NATS Monitoring: http://localhost:8223"
    for index in "${MPCIUM_NODE_INDEXES[@]}"; do
        local port=$((8080 + index))
        echo "  - MPCIUM Node $index: http://localhost:$port"
    done
    echo "  - Redis: localhost:6380"
    echo "  - PostgreSQL: localhost:5433"
    echo
    log_info "📊 Service status:"
    local docker_status=$(docker compose ps)
    mask_output "$docker_status"
    echo
    log_warning "🔐 Important: Make sure to backup your configurations!"
    echo
    log_info "📝 Useful commands:"
    echo "  - View logs: docker compose logs -f [service_name]"
    echo "  - Stop services: docker compose stop"
    echo "  - Start again: ./fystack-ignite.sh"
    echo
}

# ==================================================================================
# MAIN EXECUTION
# ==================================================================================

main() {
    print_banner
    
    # Parse command line arguments
    while [[ $# -gt 0 ]]; do
        case $1 in
            --skip-setup)
                SKIP_SETUP=true
                shift
                ;;
            --wait-time)
                WAIT_FOR_SERVICES="$2"
                shift 2
                ;;
            -h|--help)
                echo "Usage: $0 [OPTIONS]"
                echo
                echo "Options:"
                echo "  --skip-setup              Skip MPCIUM node setup (use existing configs)"
                echo "  --wait-time SECONDS       Time to wait for services to start (default: 5)"
                echo "  -h, --help                Show this help message"
                echo
                echo "Examples:"
                echo "  $0                        # Complete setup and startup"
                echo "  $0 --skip-setup           # Use existing configs, skip setup"
                echo "  $0 --wait-time 60         # Wait 60 seconds for services"
                echo
                echo "This script will:"
                echo "  1. Generate MPCIUM node configurations (unless --skip-setup)"
                echo "  2. Start infrastructure services (excluding MPCIUM nodes)"
                echo "  3. Start MPCIUM nodes (peers auto-registered on startup)"
                exit 0
                ;;
            *)
                log_error "Unknown option: $1"
                exit 1
                ;;
        esac
    done
    
    # Execute setup steps
    check_prerequisites
    keep_existing_data
    keep_existing_node_configs
    
    if [ "$SKIP_SETUP" != "true" ]; then
        run_setup_nodes
    else
        log_info "Skipping MPCIUM node setup (using existing configurations)"
    fi
    
    start_docker_services
    start_mpcium_nodes
    wait_for_apex
    wait_for_mpcium_ready
    
    print_summary
}

# Run main function with all arguments
main "$@" 
