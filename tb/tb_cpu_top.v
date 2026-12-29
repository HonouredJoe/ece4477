// =============================================================================
// File: tb/tb_cpu_top.v
// Owner: Member 3 (Branch: feat/m3-verification)
// Description:
//   Parameterized top-level verification testbench for `cpu_top` (strict
//   Verilog-2005, compiles cleanly with `iverilog -g2005 -Wall -I rtl`).
//
//   Overridable Parameters (-Ptb_cpu_top.<PARAM>=...):
//     FETCH_WIDTH, POLICY, NUM_INT_ALU, FP_LATENCY, IQ_SIZE, ROB_SIZE,
//     NUM_PREGS, BP_MODE, IMEM_DEPTH, DMEM_DEPTH,
//     IMEM_INIT_HEX, DMEM_INIT_HEX, REG_INIT_HEX, MAX_CYCLES
//
//   Runtime Plusargs:
//     +IMEM_HEX=<path>   Load instruction memory via $readmemh
//     +DMEM_HEX=<path>   Load data memory via $readmemh (after reset)
//     +VCD=<path>        Optional .vcd waveform dump for VaporView
//     +DUMP_OUT=<path>   Write R0..R31, DMEM[0..255], and all 8 perf counters
//     +TRACE_OUT=<path>  Write cycle-by-cycle fetch/commit/stall/FU CSV trace
// =============================================================================

`timescale 1ns / 1ps
`include "cpu_defs.vh"

module tb_cpu_top;

    // -------------------------------------------------------------------------
    // Overridable Top-Level Parameters (LOCKED Contract)
    // -------------------------------------------------------------------------
    parameter FETCH_WIDTH   = 2;
    parameter POLICY        = 2;
    parameter NUM_INT_ALU   = 2;
    parameter FP_LATENCY    = 3;
    parameter IQ_SIZE       = 16;
    parameter ROB_SIZE      = 32;
    parameter NUM_PREGS     = 64;
    parameter BP_MODE       = 1;
    parameter IMEM_DEPTH    = 1024;
    parameter DMEM_DEPTH    = 1024;
    parameter IMEM_INIT_HEX = "";
    parameter DMEM_INIT_HEX = "";
    parameter REG_INIT_HEX  = "";
    parameter MAX_CYCLES    = 20000;

    localparam integer DMEM_DUMP_WORDS = (DMEM_DEPTH < 256) ? DMEM_DEPTH : 256;

    // -------------------------------------------------------------------------
    // DUT Interface Signals
    // -------------------------------------------------------------------------
    reg         clk;
    reg         rst;

    wire        halted_o;
    wire [31:0] total_cycles_o;
    wire [31:0] committed_insts_o;
    wire [31:0] stall_data_cycles_o;
    wire [31:0] stall_struct_cycles_o;
    wire [31:0] stall_branch_cycles_o;
    wire [31:0] fu_int_active_cycles_o;
    wire [31:0] fu_fp_active_cycles_o;
    wire [31:0] fu_lsu_active_cycles_o;

    reg  [4:0]  dbg_reg_addr_i;
    wire [31:0] dbg_reg_data_o;
    reg  [31:0] dbg_dmem_addr_i;
    wire [31:0] dbg_dmem_data_o;

    // -------------------------------------------------------------------------
    // Instantiate Locked `cpu_top` DUT
    // -------------------------------------------------------------------------
    cpu_top #(
        .FETCH_WIDTH   (FETCH_WIDTH),
        .POLICY        (POLICY),
        .NUM_INT_ALU   (NUM_INT_ALU),
        .FP_LATENCY    (FP_LATENCY),
        .IQ_SIZE       (IQ_SIZE),
        .ROB_SIZE      (ROB_SIZE),
        .NUM_PREGS     (NUM_PREGS),
        .BP_MODE       (BP_MODE),
        .IMEM_DEPTH    (IMEM_DEPTH),
        .DMEM_DEPTH    (DMEM_DEPTH),
        .IMEM_INIT_HEX (IMEM_INIT_HEX),
        .DMEM_INIT_HEX (DMEM_INIT_HEX),
        .REG_INIT_HEX  (REG_INIT_HEX)
    ) dut (
        .clk                    (clk),
        .rst                    (rst),
        .halted_o               (halted_o),
        .total_cycles_o         (total_cycles_o),
        .committed_insts_o      (committed_insts_o),
        .stall_data_cycles_o    (stall_data_cycles_o),
        .stall_struct_cycles_o  (stall_struct_cycles_o),
        .stall_branch_cycles_o  (stall_branch_cycles_o),
        .fu_int_active_cycles_o (fu_int_active_cycles_o),
        .fu_fp_active_cycles_o  (fu_fp_active_cycles_o),
        .fu_lsu_active_cycles_o (fu_lsu_active_cycles_o),
        .dbg_reg_addr_i         (dbg_reg_addr_i),
        .dbg_reg_data_o         (dbg_reg_data_o),
        .dbg_dmem_addr_i        (dbg_dmem_addr_i),
        .dbg_dmem_data_o        (dbg_dmem_data_o)
    );

    // -------------------------------------------------------------------------
    // Clock Generator (10 ns period = 100 MHz)
    // -------------------------------------------------------------------------
    initial clk = 1'b0;
    always #5 clk = ~clk;

    // -------------------------------------------------------------------------
    // Plusarg Buffers & Simulation Bookkeeping (Strict Verilog-2005)
    // -------------------------------------------------------------------------
    reg [8*256-1:0] imem_hex_path;
    reg [8*256-1:0] dmem_hex_path;
    reg [8*256-1:0] vcd_path;
    reg [8*256-1:0] dump_out_path;
    reg [8*256-1:0] trace_out_path;

    reg             has_imem_hex;
    reg             has_dmem_hex;
    reg             has_vcd;
    reg             has_dump_out;
    reg             has_trace_out;

    integer         fd_dump;
    integer         fd_trace;
    integer         cyc;
    integer         idx;

    // -------------------------------------------------------------------------
    // Task: Dump Final Architectural State & Performance Counters via Debug Ports
    // -------------------------------------------------------------------------
    task write_final_dump;
        input halted_flag;
        integer k;
        begin
            if (has_dump_out) begin
                fd_dump = $fopen(dump_out_path, "w");
                if (fd_dump == 0) begin
                    $display("[TB ERROR] Failed to open +DUMP_OUT file: %0s", dump_out_path);
                    $fatal(1);
                end

                $fwrite(fd_dump, "HALTED=%0d\n", halted_flag);
                $fwrite(fd_dump, "FETCH_WIDTH=%0d\n", FETCH_WIDTH);
                $fwrite(fd_dump, "POLICY=%0d\n", POLICY);
                $fwrite(fd_dump, "NUM_INT_ALU=%0d\n", NUM_INT_ALU);
                $fwrite(fd_dump, "FP_LATENCY=%0d\n", FP_LATENCY);
                $fwrite(fd_dump, "IQ_SIZE=%0d\n", IQ_SIZE);
                $fwrite(fd_dump, "ROB_SIZE=%0d\n", ROB_SIZE);
                $fwrite(fd_dump, "BP_MODE=%0d\n", BP_MODE);
                $fwrite(fd_dump, "TOTAL_CYCLES=%0d\n", total_cycles_o);
                $fwrite(fd_dump, "COMMITTED_INSTS=%0d\n", committed_insts_o);
                $fwrite(fd_dump, "STALL_DATA_CYCLES=%0d\n", stall_data_cycles_o);
                $fwrite(fd_dump, "STALL_STRUCT_CYCLES=%0d\n", stall_struct_cycles_o);
                $fwrite(fd_dump, "STALL_BRANCH_CYCLES=%0d\n", stall_branch_cycles_o);
                $fwrite(fd_dump, "FU_INT_ACTIVE_CYCLES=%0d\n", fu_int_active_cycles_o);
                $fwrite(fd_dump, "FU_FP_ACTIVE_CYCLES=%0d\n", fu_fp_active_cycles_o);
                $fwrite(fd_dump, "FU_LSU_ACTIVE_CYCLES=%0d\n", fu_lsu_active_cycles_o);

                // Read R0..R31 via policy-agnostic debug port
                for (k = 0; k < 32; k = k + 1) begin
                    dbg_reg_addr_i = k[4:0];
                    #1;
                    $fwrite(fd_dump, "R%0d=%08X\n", k, dbg_reg_data_o);
                end

                // Read DMEM[0..255] via policy-agnostic byte-addressed debug port
                for (k = 0; k < DMEM_DUMP_WORDS; k = k + 1) begin
                    dbg_dmem_addr_i = k << 2;
                    #1;
                    $fwrite(fd_dump, "DMEM[%0d]=%08X\n", k, dbg_dmem_data_o);
                end

                $fclose(fd_dump);
            end
        end
    endtask

    // -------------------------------------------------------------------------
    // Main Simulation Sequence
    // -------------------------------------------------------------------------
    initial begin
        rst             = 1'b1;
        dbg_reg_addr_i  = 5'd0;
        dbg_dmem_addr_i = 32'h0000_0000;
        has_imem_hex    = 1'b0;
        has_dmem_hex    = 1'b0;
        has_vcd         = 1'b0;
        has_dump_out    = 1'b0;
        has_trace_out   = 1'b0;
        fd_dump         = 0;
        fd_trace        = 0;
        cyc             = 0;

        if ($value$plusargs("IMEM_HEX=%s", imem_hex_path))  has_imem_hex  = 1'b1;
        if ($value$plusargs("DMEM_HEX=%s", dmem_hex_path))  has_dmem_hex  = 1'b1;
        if ($value$plusargs("VCD=%s", vcd_path))            has_vcd       = 1'b1;
        if ($value$plusargs("DUMP_OUT=%s", dump_out_path))  has_dump_out  = 1'b1;
        if ($value$plusargs("TRACE_OUT=%s", trace_out_path)) has_trace_out = 1'b1;

        if (has_vcd) begin
            $dumpfile(vcd_path);
            $dumpvars(0, tb_cpu_top);
        end

        if (has_trace_out) begin
            fd_trace = $fopen(trace_out_path, "w");
            if (fd_trace == 0) begin
                $display("[TB ERROR] Failed to open +TRACE_OUT file: %0s", trace_out_path);
                $fatal(1);
            end
            $fwrite(fd_trace,
                    "CYCLE,F0_V,F0_PC,F0_INST,F1_V,F1_PC,F1_INST,COMMIT,STALL_D,STALL_S,STALL_B,FU_INT,FU_FP,FU_LSU\n");
        end

        // Load +IMEM_HEX before releasing reset (imem has no reset wipe)
        #1;
        if (has_imem_hex) begin
            for (idx = 0; idx < IMEM_DEPTH; idx = idx + 1) begin
                dut.u_imem.mem[idx] = `NOP_INST;
            end
            $readmemh(imem_hex_path, dut.u_imem.mem);
        end

        // Hold synchronous active-high reset for 3 clock edges
        repeat (3) @(posedge clk);
        @(negedge clk);
        rst = 1'b0;

        // Load +DMEM_HEX right after reset deasserts so dmem's synchronous
        // reset-clear cannot overwrite plusarg-loaded initial memory data.
        if (has_dmem_hex) begin
            for (idx = 0; idx < DMEM_DEPTH; idx = idx + 1) begin
                dut.u_dmem.mem[idx] = 32'h0000_0000;
            end
            $readmemh(dmem_hex_path, dut.u_dmem.mem);
        end

        // Run until halted_o asserts or MAX_CYCLES expires
        while (!halted_o && (cyc < MAX_CYCLES)) begin
            @(posedge clk);
            #1;
            cyc = cyc + 1;

            if (has_trace_out && !halted_o) begin
                $fwrite(fd_trace,
                        "%0d,%0d,%08X,%08X,%0d,%08X,%08X,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",
                        cyc,
                        dut.f0_valid,
                        dut.f0_pc,
                        dut.f0_inst,
                        dut.f1_valid,
                        dut.f1_pc,
                        dut.f1_inst,
                        dut.perf_commit_cnt,
                        dut.perf_stall_data,
                        dut.perf_stall_struct,
                        dut.perf_stall_branch,
                        dut.perf_fu_int_active,
                        dut.perf_fu_fp_active,
                        dut.perf_fu_lsu_active);
            end
        end

        if (has_trace_out && fd_trace != 0) begin
            $fclose(fd_trace);
        end

        if (!halted_o) begin
            $display("[TB FAIL] Timeout after %0d cycles (FETCH_WIDTH=%0d, POLICY=%0d, halted_o=0).",
                     MAX_CYCLES, FETCH_WIDTH, POLICY);
            write_final_dump(1'b0);
            $fatal(1);
        end

        // Settle one cycle after halt and dump final state + counters
        #1;
        write_final_dump(1'b1);

        $display("========================================================");
        $display("[TB PASS] cpu_top halted cleanly (FW=%0d POLICY=%0d ALU=%0d FP_LAT=%0d)",
                 FETCH_WIDTH, POLICY, NUM_INT_ALU, FP_LATENCY);
        $display("  Cycles=%0d  Committed=%0d  Stall(D=%0d S=%0d B=%0d)  FU(I=%0d F=%0d L=%0d)",
                 total_cycles_o, committed_insts_o,
                 stall_data_cycles_o, stall_struct_cycles_o, stall_branch_cycles_o,
                 fu_int_active_cycles_o, fu_fp_active_cycles_o, fu_lsu_active_cycles_o);
        $display("========================================================");
        $finish;
    end

endmodule
