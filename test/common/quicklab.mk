build-sweave-image:
	docker build --build-arg http_proxy=$(http_proxy) --build-arg https_proxy=$(https_proxy) -t sorespo-sweave-base -f ../common/Dockerfile.sweave .

# The sweave container publishes the sorespo HTTP port 80 (APIs + embedded
# Web UI) on 127.0.0.1:$(WEBUI_PORT) (see the `ports:` in each
# *.clab.yml). Discover the actual host port at parse time so port overrides
# keep working.
STRATOWEAVE_API_ORIGIN := $(shell port=$$(docker port $(TESTENV)-sweave 80/tcp 2>/dev/null | sed -n 's/.*:\([0-9][0-9]*\)$$/\1/p' | head -n 1); if [ -n "$$port" ]; then echo "http://localhost:$$port"; fi)
# The bootstrap user that sorespo starts with, and the login of the API calls
BOOTSTRAP?=--auth.bootstrap-user admin --auth.bootstrap-password admin
AUTH?=admin:admin

licenses/%:
# Ensure the symlink to the licenses private repo exists in the project root
	@if [ ! -d ../../licenses ]; then \
		echo "Error: licenses directory not found."; \
		if [ ! -d ../../../licenses ]; then \
			REMOTE_URL=$$(git remote get-url origin); \
			LICENSES_URL="$$(echo "$$REMOTE_URL" | sed -E 's|/[^/]+$$|/licenses.git|')"; \
			echo "Cloning licenses repository from $$LICENSES_URL"; \
			(cd ../../.. && git clone "$$LICENSES_URL") || \
			(echo "Failed to clone licenses repository." && exit 1); \
		else \
			echo "Found existing licenses repository at ../../../licenses"; \
		fi; \
		echo "Creating symlink to licenses directory..."; \
		ln -s ../licenses ../../licenses || \
		(echo "Failed to create symlink to licenses directory." && exit 1); \
	fi
# Copy the requested license file to the test directory. We run containerlab in
# a container, meaning we cannot follow a symlink outside of the current
# project directory.
	mkdir -p licenses
	cp ../../licenses/$* $@

.PHONY: start
start: build-sweave-image
	$(CLAB_BIN) deploy --topo $(TESTENV:sorespo-%=%).clab.yml --log-level debug --reconfigure
	@$(MAKE) --no-print-directory api-url
	@echo "SORESPO Web UI: http://localhost:$(WEBUI_PORT)"

WEBUI_HOST ?= 127.0.0.1
# Vite dev server port. The embedded UI already occupies WEBUI_PORT.
WEBUI_DEV_PORT ?= 5173
WEBUI_PIDFILE ?= logs/webui-dev.pid
WEBUI_LOG ?= logs/webui-dev.log
WEBUI_PATH := $(abspath ../../webui)

.PHONY: api-url
api-url:
	@echo "$(STRATOWEAVE_API_ORIGIN)"

.PHONY: dev-webui
dev-webui:
	@mkdir -p logs
	@listener_pid=$$(lsof -iTCP:$(WEBUI_DEV_PORT) -sTCP:LISTEN -n -P -t 2>/dev/null | head -n 1); \
	if [ -n "$$listener_pid" ]; then \
		cmd=$$(ps -p "$$listener_pid" -o args= 2>/dev/null); \
		if printf '%s' "$$cmd" | grep -Fq 'webui/node_modules/.bin/vite dev'; then \
			echo "$$listener_pid" > "$(WEBUI_PIDFILE)"; \
			echo "WebUI dev server already running on http://$(WEBUI_HOST):$(WEBUI_DEV_PORT) (pid $$listener_pid)"; \
			echo "Log: $(WEBUI_LOG)"; \
			exit 0; \
		fi; \
		echo "Port $(WEBUI_DEV_PORT) is already in use by: $$cmd"; \
		exit 1; \
	fi
	@other_webui_pids=$$(pgrep -f "$(WEBUI_PATH)/[n]ode_modules/.bin/vite dev" 2>/dev/null); \
	if [ -n "$$other_webui_pids" ]; then \
		echo "Found existing WebUI dev process(es): $$other_webui_pids"; \
		echo "Run 'make stop-dev-webui' first"; \
		exit 1; \
	fi
	@if [ -f "$(WEBUI_PIDFILE)" ]; then \
		pid=$$(cat "$(WEBUI_PIDFILE)"); \
		if kill -0 "$$pid" 2>/dev/null; then \
			echo "Tracked WebUI process $$pid is still running but not listening on port $(WEBUI_DEV_PORT)"; \
			echo "Run 'make stop-dev-webui' first"; \
			exit 1; \
		fi; \
		rm -f "$(WEBUI_PIDFILE)"; \
	fi
	@echo "Starting WebUI dev server on http://$(WEBUI_HOST):$(WEBUI_DEV_PORT)"
	@echo "Proxying API requests to $(STRATOWEAVE_API_ORIGIN)"
	@cd $(WEBUI_PATH) && nohup env STRATOWEAVE_API_ORIGIN="$(STRATOWEAVE_API_ORIGIN)" bun run dev -- --host $(WEBUI_HOST) --port $(WEBUI_DEV_PORT) --strictPort </dev/null >"$(abspath $(WEBUI_LOG))" 2>&1 &
	@sleep 3
	@listener_pid=$$(lsof -iTCP:$(WEBUI_DEV_PORT) -sTCP:LISTEN -n -P -t 2>/dev/null | head -n 1); \
	if [ -n "$$listener_pid" ]; then \
		echo "$$listener_pid" > "$(WEBUI_PIDFILE)"; \
		echo "WebUI dev server started (pid $$listener_pid)"; \
		echo "Log: $(WEBUI_LOG)"; \
	else \
		echo "Failed to start WebUI dev server"; \
		rm -f "$(WEBUI_PIDFILE)"; \
		tail -n 40 "$(WEBUI_LOG)" 2>/dev/null || true; \
		exit 1; \
	fi

.PHONY: stop-dev-webui
stop-dev-webui:
	@stopped=0; \
	for pid in $$(pgrep -f "$(WEBUI_PATH)/[n]ode_modules/.bin/vite dev" 2>/dev/null); do \
		if [ "$$pid" != "$$$$" ]; then \
			kill "$$pid" 2>/dev/null || true; \
			stopped=1; \
		fi; \
	done; \
	listener_pid=$$(lsof -iTCP:$(WEBUI_DEV_PORT) -sTCP:LISTEN -n -P -t 2>/dev/null | head -n 1); \
	if [ -n "$$listener_pid" ]; then \
		cmd=$$(ps -p "$$listener_pid" -o args= 2>/dev/null); \
		if printf '%s' "$$cmd" | grep -Fq 'webui/node_modules/.bin/vite dev'; then \
			kill "$$listener_pid" 2>/dev/null || true; \
			stopped=1; \
		else \
			echo "Port $(WEBUI_DEV_PORT) is in use by a non-WebUI process: $$cmd"; \
		fi; \
	fi; \
	if [ -f "$(WEBUI_PIDFILE)" ]; then \
		pid=$$(cat "$(WEBUI_PIDFILE)"); \
		if [ -n "$$pid" ] && [ "$$pid" != "$$$$" ] && kill -0 "$$pid" 2>/dev/null; then \
			kill "$$pid" 2>/dev/null || true; \
			stopped=1; \
		fi; \
		rm -f "$(WEBUI_PIDFILE)"; \
	fi; \
	if [ "$$stopped" -eq 1 ]; then \
		echo "WebUI dev server stopped"; \
	else \
		echo "WebUI dev server is not running"; \
	fi

.PHONY: stop
stop:
	$(CLAB_BIN) destroy --topo $(TESTENV:sorespo-%=%).clab.yml --log-level debug

.PHONY: wait $(addprefix wait-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS))
WAIT?=60
wait: $(addprefix platform-wait-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS))

.PHONY: copy
copy:
	docker cp ../../out/bin/sorespo $(TESTENV)-sweave:/sorespo
	docker cp l3vpn-svc.xml $(TESTENV)-sweave:/l3vpn-svc.xml
	docker cp netinfra.xml $(TESTENV)-sweave:/netinfra.xml

.PHONY: run
run:
	docker exec $(INTERACTIVE) $(TESTENV)-sweave /sorespo $(BOOTSTRAP) --rts-bt-dbg

ifndef CI
INTERACTIVE=-it
else
EXIT_ON_DONE=--exit-on-done
endif

.PHONY: run-and-configure
run-and-configure:
	docker exec $(INTERACTIVE) $(TESTENV)-sweave /sorespo $(BOOTSTRAP) $(EXIT_ON_DONE) netinfra.xml l3vpn-svc.xml --rts-bt-dbg

.PHONY: configure
configure:
	$(MAKE) send-config-wait FILE="netinfra.xml"
	$(MAKE) send-config-wait FILE="l3vpn-svc.xml"

.PHONY: configure-tmf640
configure-tmf640:
	settings=$$(jq -c '{"netinfra:global-settings": .["netinfra:netinfra"]["global-settings"]}' netinfra.json); \
	curl -u $(AUTH) -f -k -sS -X PUT -H "Content-Type: application/yang-data+json" -d "$$settings" $(STRATOWEAVE_API_ORIGIN)/restconf/data/netinfra:netinfra/global-settings
	$(MAKE) send-config-tmf640-stream FILE="netinfra.json" FILTER="../common/netinfra-to-tmf640.jq"
	$(MAKE) send-config-tmf640-stream FILE="l3vpn-svc.json" FILTER="../common/l3vpn-svc-to-tmf640.jq"


.PHONY: tutorial
tutorial:
	$(MAKE) -C ../../ download-release
	$(MAKE) start
	$(MAKE) copy
	$(MAKE) run

.PHONY: dev-tutorial
dev-tutorial:
	$(MAKE) -C ../../ download-release
	$(MAKE) start
	# Sleeping 30 seconds to make sure SR Linux has started properly
	sleep 30
	$(MAKE) copy
	$(MAKE) run-and-configure

.PHONY: shell
shell:
	docker exec -it $(TESTENV)-sweave bash -l


.PHONY: send-config-async
send-config-async:
	curl -u $(AUTH) -f -X PATCH -H "Content-Type: application/yang-data+xml" -H "Async: true" -d @$(FILE) $(STRATOWEAVE_API_ORIGIN)/restconf/data

.PHONY: send-config-wait
send-config-wait:
	curl -u $(AUTH) -f -X PATCH -H "Content-Type: application/yang-data+xml" -d @$(FILE) $(STRATOWEAVE_API_ORIGIN)/restconf/data

.PHONY: send-config-json-async
send-config-json-async:
	curl -u $(AUTH) -f -X PATCH -H "Content-Type: application/yang-data+json" -H "Async: true" -d @$(FILE) $(STRATOWEAVE_API_ORIGIN)/restconf/data

.PHONY: send-config-json-wait
send-config-json-wait:
	curl -u $(AUTH) -f -X PATCH -H "Content-Type: application/yang-data+json" -d @$(FILE) $(STRATOWEAVE_API_ORIGIN)/restconf/data

.PHONY: send-config-tmf640
send-config-tmf640:
	curl -u $(AUTH) -k -sS -X POST -H "Content-Type: application/json" -H "Accept: application/json" -d @$(FILE) $(STRATOWEAVE_API_ORIGIN)/tmf-api/ServiceActivationAndConfiguration/v4/service | jq '.'

.PHONY: send-config-tmf640-stream
send-config-tmf640-stream:
	set -e; \
	json_services=$$(jq -c -f "$(FILTER)" "$(FILE)"); \
	printf '%s\n' "$$json_services" | while IFS= read -r service; do \
		response=$$(curl -u $(AUTH) -f -k -sS -X POST -H "Content-Type: application/json" -H "Accept: application/json" -d "$$service" $(STRATOWEAVE_API_ORIGIN)/tmf-api/ServiceActivationAndConfiguration/v4/service); \
		printf '%s\n' "$$response" | jq '.'; \
	done

.PHONY: get-config-tmf640
get-config-tmf640:
	curl -u $(AUTH) -k -sS -H "Accept: application/json" $(STRATOWEAVE_API_ORIGIN)/tmf-api/ServiceActivationAndConfiguration/v4/service$(if $(ID),/$(ID),) | jq '.'

.PHONY: get-tmf633-service-catalog
get-tmf633-service-catalog:
	curl -u $(AUTH) -k -sS -H "Accept: application/json" $(STRATOWEAVE_API_ORIGIN)/tmf-api/serviceCatalogManagement/v4/serviceCatalog$(if $(ID),/$(ID),) | jq '.'

.PHONY: get-tmf633-service-category
get-tmf633-service-category:
	curl -u $(AUTH) -k -sS -H "Accept: application/json" $(STRATOWEAVE_API_ORIGIN)/tmf-api/serviceCatalogManagement/v4/serviceCategory$(if $(ID),/$(ID),) | jq '.'

.PHONY: get-tmf633-service-candidate
get-tmf633-service-candidate:
	curl -u $(AUTH) -k -sS -H "Accept: application/json" $(STRATOWEAVE_API_ORIGIN)/tmf-api/serviceCatalogManagement/v4/serviceCandidate$(if $(ID),/$(ID),) | jq '.'

.PHONY: get-tmf633-service-specification
get-tmf633-service-specification:
	curl -u $(AUTH) -k -sS -H "Accept: application/json" $(STRATOWEAVE_API_ORIGIN)/tmf-api/serviceCatalogManagement/v4/serviceSpecification$(if $(ID),/$(ID),) | jq '.'

.PHONY: get-config-restconf
get-config-restconf:
	curl -u $(AUTH) -f -sS -H "Accept: application/yang-data+xml" $(STRATOWEAVE_API_ORIGIN)/restconf/data

.PHONY: get-config-restconf-json
get-config-restconf-json:
	curl -u $(AUTH) -f -sS -H "Accept: application/yang-data+json" $(STRATOWEAVE_API_ORIGIN)/restconf/data | jq '.'

.PHONY: get-config0 get-config1 get-config2 get-config3
get-config0 get-config1 get-config2 get-config3:
	curl -u $(AUTH) -H "Accept: application/yang-data+xml" $(STRATOWEAVE_API_ORIGIN)/layer/$(subst get-config,,$@)

.PHONY: get-config-json0 get-config-json1 get-config-json2 get-config-json3
get-config-json0 get-config-json1 get-config-json2 get-config-json3:
	@curl -u $(AUTH) -H "Accept: application/yang-data+json" $(STRATOWEAVE_API_ORIGIN)/layer/$(subst get-config-json,,$@)

.PHONY: get-config-adata0 get-config-adata1 get-config-adata2 get-config-adata3
get-config-adata0 get-config-adata1 get-config-adata2 get-config-adata3:
	@curl -u $(AUTH) -H "Accept: application/yang-data+acton-adata" $(STRATOWEAVE_API_ORIGIN)/layer/$(subst get-config-adata,,$@)?loose=$(LAYER_CONFIG_LOOSE)

# Default for /layer/<idx> adata output (query param).
LAYER_CONFIG_LOOSE?=true

.PHONY: get-config-adata-strict0 get-config-adata-strict1 get-config-adata-strict2 get-config-adata-strict3
get-config-adata-strict0 get-config-adata-strict1 get-config-adata-strict2 get-config-adata-strict3:
	@$(MAKE) LAYER_CONFIG_LOOSE=false $(subst -strict,,$@)

# Default format for /device/<name> config endpoints (query param).
DEVICE_CONFIG_FORMAT?=xml

# /device endpoints are case-sensitive; normalize to upper-case.
upper = $(shell printf '%s' "$(1)" | tr '[:lower:]' '[:upper:]')

# "target" is the StratoWeave's intended configuration, i.e. the configuration
# *we* want on the device. Note how this is not NMDA-speak for "intended
# configuration" of the device itself.
.PHONY: $(addprefix get-target-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS))
$(addprefix get-target-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS)):
	@curl -u $(AUTH) $(STRATOWEAVE_API_ORIGIN)/device/$(call upper,$(subst get-target-,,$@))/target?format=$(DEVICE_CONFIG_FORMAT)

.PHONY: $(addprefix get-target-adata-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS))
$(addprefix get-target-adata-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS)):
	@$(MAKE) DEVICE_CONFIG_FORMAT=adata $(subst adata-,,$@)

# "running" is the currently running configuration on the device, which in
# NMDA-speak is the "intended configuration".
.PHONY: $(addprefix get-running-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS))
$(addprefix get-running-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS)):
	@curl -u $(AUTH) $(STRATOWEAVE_API_ORIGIN)/device/$(call upper,$(subst get-running-,,$@))/running?format=$(DEVICE_CONFIG_FORMAT)

.PHONY: $(addprefix get-running-adata-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS))
$(addprefix get-running-adata-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS)):
	@$(MAKE) DEVICE_CONFIG_FORMAT=adata $(subst adata-,,$@)

.PHONY: $(addprefix get-diff-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS))
$(addprefix get-diff-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS)):
	@curl -u $(AUTH) $(STRATOWEAVE_API_ORIGIN)/device/$(call upper,$(subst get-diff-,,$@))/diff?format=$(DEVICE_CONFIG_FORMAT)

.PHONY: $(addprefix get-diff-adata-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS))
$(addprefix get-diff-adata-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS)):
	@$(MAKE) DEVICE_CONFIG_FORMAT=adata $(subst adata-,,$@)

.PHONY: $(addprefix resync-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS))
$(addprefix resync-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS)):
	@curl -u $(AUTH) -X POST $(STRATOWEAVE_API_ORIGIN)/device/$(call upper,$(subst resync-,,$@))/resync

.PHONY: delete-config
delete-config:
	curl -u $(AUTH) -f -X DELETE $(STRATOWEAVE_API_ORIGIN)/restconf/data/netinfra:netinfra/router=STO-CORE-1

.PHONY: $(addprefix cli-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS) $(ROUTERS_FRR))
$(addprefix cli-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS) $(ROUTERS_FRR)): cli-%: platform-cli-%

.PHONY: $(addprefix get-dev-config-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS))
$(addprefix get-dev-config-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS)):
	docker run $(INTERACTIVE) --rm --network container:$(TESTENV)-sweave ghcr.io/stratoweave/ncurl --host $(@:get-dev-config-%=%) --port 830 --username clab --password clab@123 get-config

.PHONY: test-restconf-get
test-restconf-get:
	curl -u $(AUTH) -sS -f -H "Accept: application/yang-data+json" $(STRATOWEAVE_API_ORIGIN)/restconf/data/netinfra:netinfra/router=AMS-CORE-1 | jq '.["netinfra:router"][0].name' | grep -q "AMS-CORE-1"

.PHONY: test
test:
	$(MAKE) test-ping
	$(MAKE) test-get-config
	$(MAKE) test-restconf-get

.PHONY: test-ping
test-ping::

.PHONY: test-get-config
test-get-config:
	$(MAKE) $(addprefix get-dev-config-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS))

.PHONY: save-logs
save-logs: $(addprefix save-logs-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS))

.PHONY: $(addprefix save-logs-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS))
$(addprefix save-logs-,$(ROUTERS_XR) $(ROUTERS_CRPD) $(ROUTERS_SRL) $(ROUTERS_ARCOS)):
	mkdir -p logs
	docker logs --timestamps $(TESTENV)-$(@:save-logs-%=%) > logs/$(@:save-logs-%=%)_docker.log 2>&1
	$(MAKE) get-dev-config-$(@:save-logs-%=%) > logs/$(@:save-logs-%=%)_netconf.log || true
