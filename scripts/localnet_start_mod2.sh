#!/usr/bin/env bash

set -o errexit

# can't just use `mktemp` since syntax differs between linux and macos (thx apple)
suffix=$(openssl rand -base64 10 | tr -dc 'a-zA-Z0-9')
localnetdir="$HOME/.nym/localnets/localnet.$suffix"
mkdir -p "$localnetdir"

echo "Using $localnetdir for the localnet"

#!/usr/bin/env bash

set -o errexit

# List available IP addresses
ip_addresses=($(hostname -I))
echo "List of available IP addresses:"
for ((i=0; i<${#ip_addresses[@]}; i++)); do
  echo "$i: ${ip_addresses[i]}"
done

# Ask the user for input
read -p "Do you want to use the listed local IP addresses for the mixnodes? (y/n): " choice

# Check the user's choice
if [ "$choice" == "y" ]; then
  echo "Proceeding with the listed IP addresses for the mixnodes. The gateway will have the localhost"
elif [ "$choice" == "n" ]; then
  echo "Using localhost IP (127.0.0.1) for the mixnodes and gateway..."
  for ((i=1; i<=3; i++)); do
    sed -i "s/--host ${ip_addresses[$i]}/--host 127.0.0.1/g" "$localnetdir/mix$i.json"
  done
  sed -i "s/--host ${ip_addresses[0]}/--host 127.0.0.1/g" "$localnetdir/gateway.json"
else
  echo "Invalid choice. Please run the script again."
  exit 1
fi

# Check if the 'metrics' session already exists
if ! tmux has-session -t metrics 2>/dev/null; then
    # 'metrics' session does not exist, create it
    echo "Starting metrics tracking..."
    tmux new-session -d -s metrics -n 'Metrics' "/usr/bin/env sh -c \" RUST_LOG=debug cargo run --release --bin nym-metrics --run-metrics \"; /usr/bin/env sh -i"
    tmux split-window -h -t metrics:0 "/usr/bin/env sh -i"  # Split horizontally for an additional pane
    sleep 2  # Add some sleep time to ensure the session is created
else
    echo "'metrics' session already exists."
fi

echo "initialising mixnode1..."
RUST_LOG=debug cargo run --release --bin nym-mixnode -- init --id "mix1-$suffix" --host ${ip_addresses[1]} --mix-port 10001 --verloc-port 20001 --http-api-port 30001 --output=json >> "$localnetdir/mix1.json"

echo "initialising mixnode2..."
RUST_LOG=debug cargo run --release --bin nym-mixnode -- init --id "mix2-$suffix" --host ${ip_addresses[2]} --mix-port 10002 --verloc-port 20002 --http-api-port 30002 --output=json >> "$localnetdir/mix2.json"

echo "initialising mixnode3..."
RUST_LOG=debug cargo run --release --bin nym-mixnode -- init --id "mix3-$suffix" --host ${ip_addresses[3]} --mix-port 10003 --verloc-port 20003 --http-api-port 30003 --output=json >> "$localnetdir/mix3.json"

echo "initialising gateway..."
RUST_LOG=debug cargo run --release --bin nym-gateway -- init --id "gateway-$suffix" --host 127.0.0.1 --mix-port 10004 --clients-port 9000 --output=json >> "$localnetdir/gateway.json"

# build the topology
echo "combining json files..."
python3 build_topology.py "$localnetdir"
networkfile=$localnetdir/network.json
echo "the full network file is located at $networkfile"

# start up the mixnet
# control the ctrl+c command to exit the program, the script will trap the interrupt signal
trap 'tmux kill-session -t localnet' INT 
echo "starting the mixnet..."
tmux start-server

# modified RUST_LOG in order to see DEBUG logging
tmux new-session -d -s localnet -n Mixnet -d "/usr/bin/env sh -c \" RUST_LOG=debug cargo run --release --bin nym-mixnode -- run --id mix1-$suffix \""
tmux split-window -t localnet:0 "/usr/bin/env sh -c \" RUST_LOG=debug cargo run --release --bin nym-mixnode -- run --id mix2-$suffix \""
tmux split-window -t localnet:0 "/usr/bin/env sh -c \" RUST_LOG=debug cargo run --release --bin nym-mixnode -- run --id mix3-$suffix \""
tmux split-window -t localnet:0 "/usr/bin/env sh -c \" RUST_LOG=debug cargo run --release --bin nym-gateway -- run --id gateway-$suffix \""

# tmux split-window -t localnet:0 "/usr/bin/env sh -c \"RUST_LOG=debug cargo run --release --bin nym-gateway -- run --id gateway-$suffix\""

echo "waiting for nym-gateway to launch on port 9000..."
while ! nc -z localhost 9000; do
  sleep 2
done
echo "nym-gateway launched"

# initialise the clients
# network requester is responsible for handling or managing network requests within the created network environment. 
echo "initialising network requester..."
RUST_LOG=debug cargo run --release --bin nym-network-requester -- init --id "network-requester-$suffix" --open-proxy=true --custom-mixnet "$networkfile" --output=json >> "$localnetdir/network_requester.json"
address=$(jq -r .client_address "$localnetdir/network_requester.json")

echo "initialising socks5 client..."
RUST_LOG=debug cargo run --release --bin nym-socks5-client -- init --id "socks5-client-$suffix" --provider "$address" --custom-mixnet "$networkfile" --no-cover

# Check if the 'mainapp' session already exists
if ! tmux has-session -t mainapp 2>/dev/null; then
    # 'mainapp' session does not exist, create it
    echo "Starting GUI and main loop..."
    tmux new-session -d -s mainapp -n 'Main App' "/usr/bin/env sh -c \" RUST_LOG=debug cargo run --release --bin nym-mixnode \"; /usr/bin/env sh -i"
    sleep 2  # Add some sleep time to ensure the session is created
else
    echo "'mainapp' session already exists."
fi

# After creating 'mainapp' session
sleep 5  # Add more sleep time to ensure the sessions are created# After creating 'mainapp' session
sleep 5  # Add more sleep time to ensure the sessions are created

# startup the clients
tmux new-window -t 1 -n 'Clients' -d "/usr/bin/env sh -c \" RUST_LOG=debug cargo run --release --bin nym-network-requester -- run --id network-requester-$suffix --custom-mixnet $networkfile \"; /usr/bin/env sh -i"
tmux split-window -t 1 -v "/usr/bin/env sh -c \" RUST_LOG=debug cargo run --release --bin nym-socks5-client -- run --id socks5-client-$suffix --custom-mixnet $networkfile \"; /usr/bin/env sh -i"

# prepare the command to test the socks5
tmux send-keys -t 1 "time curl -x socks5h://127.0.0.1:1080 https://test-download-files-nym.s3.amazonaws.com/download-files/1MB.zip --output /dev/null 2>&1" C-m

tmux select-layout -t 0 tiled
tmux select-layout -t 1 tiled

# Check if the 'localnet' session already exists
if tmux has-session -t localnet 2>/dev/null; then
    # 'localnet' session exists, kill it
    tmux kill-session -t localnet
fi

# Check if the 'localnet' session already exists
if tmux has-session -t localnet 2>/dev/null; then
    # 'localnet' session exists, kill it
    tmux kill-session -t localnet
fi

# Especifica el binario a ejecutar para localnet
localnet_binary="nym-mixnode"  # Reemplaza con el binario que desees ejecutar

# Create a new tmux session for localnet
tmux new-session -d -s localnet -n Mixnet "/usr/bin/env sh -c \" RUST_LOG=debug cargo run --release --bin $localnet_binary -- run --id mix1-$suffix \"; /usr/bin/env sh -i"
tmux split-window -t localnet:0 "/usr/bin/env sh -c \" RUST_LOG=debug cargo run --release --bin $localnet_binary -- run --id mix2-$suffix \"; /usr/bin/env sh -i"
tmux split-window -t localnet:0 "/usr/bin/env sh -c \" RUST_LOG=debug cargo run --release --bin $localnet_binary -- run --id mix3-$suffix \"; /usr/bin/env sh -i"
tmux split-window -t localnet:0 "/usr/bin/env sh -c \" RUST_LOG=debug cargo run --release --bin nym-gateway -- run --id gateway-$suffix \"; /usr/bin/env sh -i"

# Especifica el binario a ejecutar para metrics
metrics_binary="nym-network-statistics"  # Reemplaza con el binario que desees ejecutar para métricas

# Open a new terminal for metrics
gnome-terminal --tab --title="Metrics" -- /usr/bin/env sh -c "RUST_LOG=debug cargo run --release --bin $metrics_binary; /usr/bin/env sh -i"

# Attach to the localnet session
tmux attach -t localnet

