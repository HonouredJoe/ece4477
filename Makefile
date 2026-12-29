# ECE447 Advanced Computer Architecture (Fall 2026, Nile University)
# 2-Way Superscalar 32-bit RISC Processor — Build & Verification Makefile

IVERILOG       := iverilog
VVP            := vvp
PYTHON         := python3
IVERILOG_FLAGS := -g2005 -Wall -I rtl

RTL_DIR        := rtl
TB_DIR         := tb
UNIT_TB_DIR    := tb/unit
BUILD_DIR      := build

RTL_SRCS       := $(wildcard $(RTL_DIR)/*.v)
UNIT_TBS       := $(wildcard $(UNIT_TB_DIR)/tb_*.v)

# Default top-level simulation parameters (override on CLI, e.g. make sim POLICY=0 FETCH_WIDTH=1)
FETCH_WIDTH    ?= 2
POLICY         ?= 2
NUM_INT_ALU    ?= 2
FP_LATENCY     ?= 3
IQ_SIZE        ?= 16
ROB_SIZE       ?= 32
NUM_PREGS      ?= 64
BP_MODE        ?= 1
PROG           ?=

.PHONY: all lint compile test_unit \
        test_frontend test_exec_mem test_inorder test_rename_rob test_ooo \
        sim regress plots clean help

all: lint

help:
	@echo "ECE447 Superscalar Processor Makefile Targets:"
	@echo "  make lint            - Compile-check all RTL modules with iverilog -g2005 -Wall"
	@echo "  make test_unit       - Compile and run all unit testbenches in tb/unit/tb_*.v"
	@echo "  make test_frontend   - Run Member 1 unit testbench (tb/unit/tb_frontend.v)"
	@echo "  make test_exec_mem   - Run Member 2 unit testbench (tb/unit/tb_exec_mem.v)"
	@echo "  make test_inorder    - Run Member 4 unit testbench (tb/unit/tb_inorder_core.v)"
	@echo "  make test_rename_rob - Run Member 5 unit testbench (tb/unit/tb_rename_rob.v)"
	@echo "  make test_ooo        - Run Member 6 unit testbench (tb/unit/tb_ooo_core.v)"
	@echo "  make sim             - Run top-level simulation (tb/tb_cpu_top.v, Member 3)"
	@echo "  make regress         - Run Golden ISS vs RTL regression (scripts/run_regression.py, Member 3)"
	@echo "  make plots           - Generate benchmark charts (scripts/plot_results.py, Member 3)"
	@echo "  make clean           - Remove build/ and generated waveform/hex artifacts"

$(BUILD_DIR):
	@mkdir -p $(BUILD_DIR)

lint: $(BUILD_DIR)
	@echo "[LINT] Compiling all RTL sources with $(IVERILOG) $(IVERILOG_FLAGS)..."
	$(IVERILOG) $(IVERILOG_FLAGS) -s cpu_top -o $(BUILD_DIR)/cpu_top_lint.vvp $(RTL_SRCS)
	@echo "[LINT] PASS — zero errors."

compile: lint

define RUN_UNIT_TB
	@if [ ! -f "$(UNIT_TB_DIR)/$(1).v" ]; then \
		echo "[UNIT] $(UNIT_TB_DIR)/$(1).v not yet implemented ($(2))."; \
		exit 1; \
	fi
	@echo "[UNIT] Compiling and running $(UNIT_TB_DIR)/$(1).v..."
	$(IVERILOG) $(IVERILOG_FLAGS) -o $(BUILD_DIR)/$(1).vvp $(UNIT_TB_DIR)/$(1).v $(RTL_SRCS)
	$(VVP) $(BUILD_DIR)/$(1).vvp
endef

test_frontend: $(BUILD_DIR)
	$(call RUN_UNIT_TB,tb_frontend,Member 1)

test_exec_mem: $(BUILD_DIR)
	$(call RUN_UNIT_TB,tb_exec_mem,Member 2)

test_inorder: $(BUILD_DIR)
	$(call RUN_UNIT_TB,tb_inorder_core,Member 4)

test_rename_rob: $(BUILD_DIR)
	$(call RUN_UNIT_TB,tb_rename_rob,Member 5)

test_ooo: $(BUILD_DIR)
	$(call RUN_UNIT_TB,tb_ooo_core,Member 6)

test_unit: $(BUILD_DIR)
	@if [ -z "$(UNIT_TBS)" ]; then \
		echo "[UNIT] No unit testbenches found in $(UNIT_TB_DIR)/tb_*.v yet — skipping."; \
	else \
		set -e; \
		for tb in $(UNIT_TBS); do \
			name=$$(basename $$tb .v); \
			echo "[UNIT] Compiling and running $$tb..."; \
			$(IVERILOG) $(IVERILOG_FLAGS) -o $(BUILD_DIR)/$$name.vvp $$tb $(RTL_SRCS); \
			$(VVP) $(BUILD_DIR)/$$name.vvp; \
		done; \
		echo "[UNIT] All unit testbenches PASSED."; \
	fi

sim: $(BUILD_DIR)
	@if [ ! -f $(TB_DIR)/tb_cpu_top.v ]; then \
		echo "[SIM] $(TB_DIR)/tb_cpu_top.v not yet implemented (Member 3)."; \
		exit 1; \
	fi
	$(IVERILOG) $(IVERILOG_FLAGS) \
		-Ptb_cpu_top.FETCH_WIDTH=$(FETCH_WIDTH) \
		-Ptb_cpu_top.POLICY=$(POLICY) \
		-Ptb_cpu_top.NUM_INT_ALU=$(NUM_INT_ALU) \
		-Ptb_cpu_top.FP_LATENCY=$(FP_LATENCY) \
		-Ptb_cpu_top.IQ_SIZE=$(IQ_SIZE) \
		-Ptb_cpu_top.ROB_SIZE=$(ROB_SIZE) \
		-Ptb_cpu_top.NUM_PREGS=$(NUM_PREGS) \
		-Ptb_cpu_top.BP_MODE=$(BP_MODE) \
		-o $(BUILD_DIR)/tb_cpu_top.vvp $(TB_DIR)/tb_cpu_top.v $(RTL_SRCS)
	$(VVP) $(BUILD_DIR)/tb_cpu_top.vvp $(if $(PROG),+IMEM_HEX=$(PROG),)

regress:
	@if [ ! -f scripts/run_regression.py ]; then \
		echo "[REGRESS] scripts/run_regression.py not yet implemented (Member 3)."; \
		exit 1; \
	fi
	$(PYTHON) scripts/run_regression.py

plots:
	@if [ ! -f scripts/plot_results.py ]; then \
		echo "[PLOTS] scripts/plot_results.py not yet implemented (Member 3)."; \
		exit 1; \
	fi
	$(PYTHON) scripts/plot_results.py

clean:
	rm -rf $(BUILD_DIR) *.vcd *.vvp *.out
