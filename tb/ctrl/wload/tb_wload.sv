// tb_wload: unit bench for wload, run together with wb_pair.
//
// DUT          rtl/ctrl/wload/wload.sv and rtl/ctrl/wb_pair/wb_pair.sv, AW = 10, wired as
//              in accel_top (wb_we/wb_waddr/wb_wdata/active into wb_pair)
// Stimulus     axis_src plays a w_img (docs/contracts.md, Contract 2) on s_valid/s_data/s_ready
//              with random gaps.
// Reference    a consumer model: waits a random time after nxt_valid, pulses swap, then reads
//              the whole active half through wb_pair (RD_LAT = 2) and the CURRENT parameters,
//              and compares them with the block it expects from the image it sent.
// Assertions   s_ready low whenever nxt_valid is high. A write never targets the active half.
//              nxt_valid falls only on swap. active changes only on swap. Exactly K + 8 words
//              accepted per block. No word accepted in L_IDLE or L_HOLD.
// Must hit     every loader state; a stall inside the parameter words and inside the weight
//              words; a swap on the first possible cycle; a swap after a long wait; the final
//              block of a layer.
// Done when    every task below passes and every assertion has been seen active at least once.
// Spec         docs/verification.md, section 6.4. docs/architecture.md, sections 6.4 and 6.5.
//
// Each test in the plan is a task below; the initial block runs them in order.
// Bench rules: docs/verification.md, section 2.

// tb_wload: unit bench for wload, run together with wb_pair.
//
// DUT          rtl/ctrl/wload/wload.sv and rtl/ctrl/wb_pair/wb_pair.sv, AW = 10, wired as
//              in accel_top (wb_we/wb_waddr/wb_wdata/active into wb_pair)
// Stimulus     axis_src plays a w_img (docs/contracts.md, Contract 2) on s_valid/s_data/s_ready
//              with random gaps.
// Reference    a consumer model: waits a random time after nxt_valid, pulses swap, then reads
//              the whole active half through wb_pair (RD_LAT = 2) and the CURRENT parameters,
//              and compares them with the block it expects from the image it sent.
// Assertions   s_ready low whenever nxt_valid is high. A write never targets the active half.
//              nxt_valid falls only on swap. active changes only on swap. Exactly K + 8 words
//              accepted per block. No word accepted in L_IDLE or L_HOLD.
// Must hit     every loader state; a stall inside the parameter words and inside the weight
//              words; a swap on the first possible cycle; a swap after a long wait; the final
//              block of a layer.
// Done when    every task below passes and every assertion has been seen active at least once.
// Spec         docs/verification.md, section 6.4. docs/architecture.md, sections 6.4 and 6.5.
//
// Each test in the plan is a task below; the initial block runs them in order.
// Bench rules: docs/verification.md, section 2.
//
// How the pieces fit
//   - Bench-driven signals (rst, start, k, n_tiles, swap, raddr) change only on negedge clk.
//   - The monitor (always @(posedge clk)) samples everything just before each rising edge.
//   - axis_src is reached only through the four src_* adapters below, using its push,
//     set_gap_pct and clear tasks and its pending queue (docs: axis_src header).
//   - axis_src keeps its queue on rst but drops the word on offer, so tests that reset in the
//     middle of a stream call src_flush() as well.


module tb_wload;
  import tb_pkg::*;
 
  localparam int AW     = 10;
  localparam int RD_LAT = 2;
  localparam int WD_MAX = 200000;   // watchdog: longest any single wait may take, in cycles
 
  logic             clk = 1'b0;
  logic             rst = 1'b1;
  logic             start = 1'b0;
  logic [10:0]      k = 11'd1;
  logic [15:0]      n_tiles = 16'd1;
  logic             s_valid;
  logic [63:0]      s_data;
  logic             s_ready;
  logic             s_last;
  logic             swap = 1'b0;
  logic             active;
  logic             nxt_valid;
  logic             wb_we;
  logic [AW-1:0]    wb_waddr;
  logic [63:0]      wb_wdata;
  logic [7:0][31:0] cur_bias;
  logic [7:0][31:0] nxt_bias;
  logic [7:0][15:0] cur_m0;
  logic [7:0][5:0]  cur_sh;
  logic [AW-1:0]    raddr = '0;
  logic [63:0]      rdata;
 
  always #5 clk = ~clk;
 
  wload #(.AW(AW)) dut (
    .clk, .rst, .start, .k, .n_tiles, .s_valid, .s_data, .s_ready, .swap, .active,
    .nxt_valid, .wb_we, .wb_waddr, .wb_wdata, .cur_bias, .nxt_bias, .cur_m0, .cur_sh
  );
 
  wb_pair #(.AW(AW)) u_wb (
    .clk, .rst, .we(wb_we), .waddr(wb_waddr), .wdata(wb_wdata), .active, .raddr, .rdata
  );
 
  axis_src #(.W(64)) u_src (
    .clk, .rst, .tdata(s_data), .tvalid(s_valid), .tready(s_ready), .tlast(s_last)
  );
 
  // ------------------------------------------------------------------
  // axis_src adapters: the ONLY place that knows axis_src's interface.
  // ------------------------------------------------------------------
  task automatic src_push(input logic [63:0] w, input bit last);
    u_src.push(w, last);               // queue one word; last marks the end of the w_img
  endtask
 
  task automatic src_set_gap(input int pct);
    u_src.set_gap_pct(pct);            // chance (percent) of an idle cycle between words
  endtask
 
  task automatic src_flush();
    u_src.clear();                     // drop every queued word not yet on offer (call at negedge)
  endtask
 
  function automatic int src_pending();
    return u_src.pending.size() + (s_valid ? 1 : 0);   // queued words plus the one on offer
  endfunction
 
  // ------------------------------------------------------------------
  // Exact-width wrappers around tb_pkg::check (which takes 280-bit values), so no call
  // site needs an implicit width conversion.
  // ------------------------------------------------------------------
  function automatic void chk6 (input string tag, input logic [5:0]  got, input logic [5:0]  exp);
    check(tag, vec_t'(got), vec_t'(exp));
  endfunction
  function automatic void chk16(input string tag, input logic [15:0] got, input logic [15:0] exp);
    check(tag, vec_t'(got), vec_t'(exp));
  endfunction
  function automatic void chk32(input string tag, input logic [31:0] got, input logic [31:0] exp);
    check(tag, vec_t'(got), vec_t'(exp));
  endfunction
  function automatic void chk64(input string tag, input logic [63:0] got, input logic [63:0] exp);
    check(tag, vec_t'(got), vec_t'(exp));
  endfunction
  function automatic void chk_int(input string tag, input int unsigned got, input int unsigned exp);
    check(tag, vec_t'(got), vec_t'(exp));
  endfunction
  function automatic void known64(input string tag, input logic [63:0] val);
    check_known(tag, vec_t'(val), 64);
  endfunction
 
  // ------------------------------------------------------------------
  // Expected image of the layer being run
  // ------------------------------------------------------------------
  logic [63:0] par_q [$];   // 8 parameter words per block, block b at [b*8 +: 8]
  logic [63:0] wgt_q [$];   // K weight words per block,    block b at [b*K +: K]
  bit          rd_busy = 1'b0;   // high while the consumer reads the active half
 
  function automatic logic [31:0] f_bias(input logic [63:0] w); return w[31:0];  endfunction
  function automatic logic [15:0] f_m0  (input logic [63:0] w); return w[47:32]; endfunction
  function automatic logic [5:0]  f_sh  (input logic [63:0] w); return w[53:48]; endfunction
 
  // ------------------------------------------------------------------
  // Monitor state (assertions and cover points)
  // ------------------------------------------------------------------
  int unsigned mon_words = 0;   // words accepted in the current block
  int unsigned mon_total = 0;   // words accepted since the layer started
  int unsigned mon_swaps = 0;   // swaps seen since the layer started
  bit          mon_layer = 0;   // high from start until the final swap
  int unsigned nv_age    = 0;   // samples nxt_valid has already been high
  bit          prev_ok   = 0;   // the previous sample can be compared against
  bit          nv_q = 0, act_q = 0, hs_q = 0;
  logic [7:0][31:0] cb_q;
  logic [7:0][15:0] cm_q;
  logic [7:0][5:0]  cs_q;
 
  always @(posedge clk) begin
    bit acc, hs, exp_we;
    int unsigned blk_words;       // K + 8, the words in one block
    if (rst) begin
      mon_words = 0; mon_total = 0; mon_swaps = 0; mon_layer = 0; nv_age = 0; prev_ok = 0;
    end else begin
      if ($isunknown({s_ready, nxt_valid, active, wb_we}))
        $fatal(1, "X/Z on s_ready, nxt_valid, active or wb_we");
 
      blk_words = 32'(k) + 32'd8;
      acc = s_valid && s_ready;       // a word moves this edge
      hs  = swap && nxt_valid;        // a swap is taken this edge
 
      // ---- handshake rules ----
      if (nxt_valid && s_ready)
        $fatal(1, "s_ready is high while nxt_valid is high");
      if (!mon_layer && s_ready)
        $fatal(1, "s_ready is high with no layer running (L_IDLE)");
      if (mon_layer && !nxt_valid && !s_ready)
        $fatal(1, "s_ready is low while a block is loading");
      if (acc && mon_words >= blk_words)
        $fatal(1, "more than K+8 = %0d words accepted in one block", blk_words);
      if (nxt_valid && s_valid) cover_hit("a_stall_in_hold");
      if (!mon_layer && s_valid) cover_hit("a_offered_idle");
      if (!mon_layer && !nxt_valid) cover_hit("c_state_idle");
      if (nxt_valid) cover_hit("c_state_hold");
 
      // ---- writes into wb_pair: only weight words, in order, at address k ----
      exp_we = acc && (mon_words >= 8);
      if (wb_we !== exp_we)
        $fatal(1, "wb_we = %b, expected %b (word %0d of the block)", wb_we, exp_we, mon_words);
      if (exp_we) begin
        if (wb_waddr !== AW'(mon_words - 8))
          $fatal(1, "wb_waddr = %0d, expected %0d", wb_waddr, mon_words - 8);
        if (wb_wdata !== s_data)
          $fatal(1, "wb_wdata = %h, expected %h", wb_wdata, s_data);
      end
      if (wb_we && (nxt_valid || hs))
        $fatal(1, "write into wb_pair while the block is complete or being swapped in");
      if (wb_we && rd_busy) cover_hit("a_write_during_read");
 
      // ---- word accounting and state coverage ----
      if (acc) begin
        if (mon_words < 8) begin
          cover_hit("c_state_param");
          if (mon_swaps > 0) cover_hit("a_cur_stable_during_load");
        end else begin
          cover_hit("c_state_wgt");
        end
        mon_words++;
        mon_total++;
      end else if (mon_layer && !nxt_valid) begin
        if (mon_words > 0 && mon_words < 8)       cover_hit("c_stall_param");
        if (mon_words > 8 && mon_words < blk_words) cover_hit("c_stall_wgt");
      end
 
      // ---- nxt_valid rises only when the block holds exactly K + 8 words ----
      if (nxt_valid && nv_age == 0) begin
        if (mon_words != blk_words)
          $fatal(1, "block complete after %0d words, expected %0d", mon_words, blk_words);
        cover_hit("a_count_exact");
      end
 
      // ---- swap handshake ----
      if (hs) begin
        if (nv_age == 0)   cover_hit("c_swap_first_cycle");
        if (nv_age >= 200) cover_hit("c_swap_long_wait");
        mon_words = 0;
        mon_swaps++;
        if (mon_swaps == 32'(n_tiles)) begin
          cover_hit("c_final_block");
          mon_layer = 0;
          mon_swaps = 0;
        end
      end
 
      // ---- changes since the previous sample ----
      if (prev_ok) begin
        if (nv_q && !nxt_valid && !hs_q)
          $fatal(1, "nxt_valid fell without a swap");
        if (hs_q && nxt_valid)
          $fatal(1, "nxt_valid still high after the swap");
        if (active !== act_q && !hs_q)
          $fatal(1, "active changed without a swap");
        if (hs_q && active === act_q)
          $fatal(1, "active did not change on the swap");
        if (!hs_q && (cur_bias !== cb_q || cur_m0 !== cm_q || cur_sh !== cs_q))
          $fatal(1, "cur_bias/cur_m0/cur_sh changed without a swap");
        if (hs_q) begin
          cover_hit("a_nv_falls_on_swap");
          cover_hit("a_active_flips_on_swap");
        end
      end
 
      if (start && !mon_layer) begin
        mon_layer = 1; mon_words = 0; mon_total = 0; mon_swaps = 0;
      end
 
      nv_age  = nxt_valid ? nv_age + 1 : 0;
      nv_q    = nxt_valid;
      act_q   = active;
      hs_q    = hs;
      cb_q    = cur_bias;
      cm_q    = cur_m0;
      cs_q    = cur_sh;
      prev_ok = 1;
    end
  end
 
  // ------------------------------------------------------------------
  // Layer generation and streaming
  // ------------------------------------------------------------------
  // Fill par_q / wgt_q with a random layer. With extremes = 1 the parameter fields take
  // min/max/negative values and the ignored bits 63:54 alternate between all 0 and all 1.
  task automatic gen_layer(input int kk, input int nt, input bit extremes);
    logic [31:0] bias;
    logic [15:0] m0;
    logic [5:0]  sh;
    logic [9:0]  junk;
    int          idx;
    par_q.delete();
    wgt_q.delete();
    for (int b = 0; b < nt; b++) begin
      for (int c = 0; c < 8; c++) begin
        bias = 32'($urandom); m0 = 16'($urandom); sh = 6'($urandom); junk = 10'($urandom);
        if (extremes) begin
          idx = (c + b) % 8;
          case (idx)
            0: begin bias = 32'h8000_0000; m0 = 16'h0000; sh = 6'd0;  end
            1: begin bias = 32'h7FFF_FFFF; m0 = 16'hFFFF; sh = 6'd63; end
            2: begin bias = 32'hFFFF_FFFF; m0 = 16'h8000; sh = 6'd32; end
            3: begin bias = 32'h0000_0000; m0 = 16'h0001; sh = 6'd1;  end
            4: begin bias = 32'h0000_0001; m0 = 16'h7FFF; sh = 6'd31; end
            5: begin bias = 32'hFFFF_FFFE; m0 = 16'hAAAA; sh = 6'd21; end
            6: bias[31] = 1'b1;
            default: bias[31] = 1'b0;
          endcase
          junk = ((c % 2) != 0) ? 10'h3FF : 10'h000;
        end
        par_q.push_back({junk, sh, m0, bias});
      end
      for (int i = 0; i < kk; i++) wgt_q.push_back({$urandom, $urandom});
    end
  endtask
 
  // Generate a layer and queue its whole stream: per block, 8 parameter words then K weights.
  task automatic launch_layer(input int kk, input int nt, input int gap_pct, input bit extremes);
    gen_layer(kk, nt, extremes);
    @(negedge clk);
    k       = 11'(kk);
    n_tiles = 16'(nt);
    src_set_gap(gap_pct);
    for (int b = 0; b < nt; b++) begin
      for (int c = 0; c < 8; c++) src_push(par_q[b*8 + c], 1'b0);
      for (int i = 0; i < kk; i++)
        src_push(wgt_q[b*kk + i], (b == nt - 1) && (i == kk - 1));
    end
  endtask
 
  task automatic pulse_start();
    @(negedge clk); start = 1'b1;
    @(negedge clk); start = 1'b0;
  endtask
 
  task automatic wait_nxt_valid();
    int n = 0;
    do begin
      @(negedge clk);
      n++;
      if (n > WD_MAX) $fatal(1, "timeout waiting for nxt_valid");
    end while (nxt_valid !== 1'b1);
  endtask
 
  task automatic wait_words(input int target);
    int n = 0;
    while (mon_words < target) begin
      @(negedge clk);
      n++;
      if (n > WD_MAX) $fatal(1, "timeout waiting for %0d accepted words", target);
    end
  endtask
 
  // ------------------------------------------------------------------
  // Consumer model
  // ------------------------------------------------------------------
  function automatic int pick_delay(input int mode);
    case (mode)
      0:       return 0;                      // swap on the first possible cycle
      1:       return $urandom_range(10, 0);
      2:       return $urandom_range(300, 0);
      default: return 600;                    // long wait
    endcase
  endfunction
 
  // CURRENT parameters must equal block b's parameter words.
  task automatic check_cur(input int b, input string when_s);
    logic [63:0] pw;
    for (int c = 0; c < 8; c++) begin
      pw = par_q[b*8 + c];
      if (cur_bias[c] !== f_bias(pw))
        chk32($sformatf("%s: cur_bias[%0d], block %0d", when_s, c, b), cur_bias[c], f_bias(pw));
      if (cur_m0[c] !== f_m0(pw))
        chk16($sformatf("%s: cur_m0[%0d], block %0d", when_s, c, b), cur_m0[c], f_m0(pw));
      if (cur_sh[c] !== f_sh(pw))
        chk6($sformatf("%s: cur_sh[%0d], block %0d", when_s, c, b), cur_sh[c], f_sh(pw));
    end
  endtask
 
  // Take block b: wait until it is ready, swap, then read back the active half.
  task automatic consume_block(input int b, input int kk, input int delay);
    logic [63:0] pw;
    logic [63:0] exp_w;
    int          idx;
 
    wait_nxt_valid();
 
    // NEXT holds block b; CURRENT must still hold block b-1.
    for (int c = 0; c < 8; c++) begin
      pw = par_q[b*8 + c];
      if (nxt_bias[c] !== f_bias(pw))
        chk32($sformatf("before swap: nxt_bias[%0d], block %0d", c, b), nxt_bias[c], f_bias(pw));
    end
    if (b > 0) check_cur(b - 1, "before swap");
 
    repeat (delay) @(negedge clk);
    swap = 1'b1;
    @(negedge clk);
    swap = 1'b0;
 
    if (nxt_valid !== 1'b0) $fatal(1, "nxt_valid still high after swap (block %0d)", b);
    check_cur(b, "after swap");
 
    // Read the whole active half; the loader is already filling the other half.
    rd_busy = 1'b1;
    for (int t = 0; t < kk + RD_LAT; t++) begin
      @(negedge clk);
      if (t >= RD_LAT) begin
        idx   = t - RD_LAT;
        exp_w = wgt_q[b*kk + idx];
        if ($isunknown(rdata)) known64($sformatf("rdata, block %0d word %0d", b, idx), rdata);
        if (rdata !== exp_w)
          chk64($sformatf("readback, block %0d word %0d", b, idx), rdata, exp_w);
      end
      raddr = (t < kk) ? AW'(t) : '0;
    end
    rd_busy = 1'b0;
    raddr   = '0;
    cover_hit("a_rdata_known");
 
    check_cur(b, "after readback");
  endtask
 
  task automatic end_layer_checks(input int nt, input int kk);
    repeat (4) @(negedge clk);
    if (nxt_valid !== 1'b0) $fatal(1, "nxt_valid high after the final swap");
    if (s_ready   !== 1'b0) $fatal(1, "s_ready high after the final swap (loader not in L_IDLE)");
    chk_int("words accepted in the layer", mon_total, nt * (kk + 8));
    if (src_pending() != 0) $fatal(1, "%0d words left in the source", src_pending());
  endtask
 
  task automatic consume_layer(input int nt, input int kk, input int swap_mode);
    for (int b = 0; b < nt; b++) consume_block(b, kk, pick_delay(swap_mode));
    end_layer_checks(nt, kk);
  endtask
 
  // One full layer: stream it, start the loader, consume every block.
  //   swap_mode: 0 swap at once, 1 short random wait, 2 long random wait, 3 fixed 600 cycles
  //   pre_start: idle cycles with the stream already offered before start is pulsed
  task automatic run_layer(input int kk, input int nt, input int gap_pct, input int swap_mode,
                           input int pre_start, input bit extremes);
    launch_layer(kk, nt, gap_pct, extremes);
    repeat (pre_start) @(negedge clk);
    pulse_start();
    consume_layer(nt, kk, swap_mode);
  endtask
 
  task automatic reset_dut();
    @(negedge clk); rst = 1'b1;
    repeat (3) @(negedge clk);
    rst = 1'b0;
    repeat (2) @(negedge clk);
  endtask
 
  task automatic declare_covers();
    cover_declare("c_state_idle");
    cover_declare("c_state_param");
    cover_declare("c_state_wgt");
    cover_declare("c_state_hold");
    cover_declare("c_stall_param");
    cover_declare("c_stall_wgt");
    cover_declare("c_swap_first_cycle");
    cover_declare("c_swap_long_wait");
    cover_declare("c_final_block");
    cover_declare("a_stall_in_hold");
    cover_declare("a_offered_idle");
    cover_declare("a_write_during_read");
    cover_declare("a_count_exact");
    cover_declare("a_nv_falls_on_swap");
    cover_declare("a_active_flips_on_swap");
    cover_declare("a_cur_stable_during_load");
    cover_declare("a_rdata_known");
  endtask
 
  initial begin
    void'(get_seed());
    declare_covers();
    reset_dut();
    test_k_extremes();
    test_one_block();
    test_three_blocks_fast_swap();
    test_param_fields();
    test_no_extra_words();
    test_stream_before_start();
    test_reset_midway();
    test_random();
    finish_pass();
  end
 
  // 1. Layers with K = 1 and K = 1,024 (fills a half exactly); fails if any weight or parameter reads back wrong.
  task automatic test_k_extremes();
    run_layer(1,    2, 0,  0, 0, 0);   // smallest block: 8 parameter words + 1 weight
    run_layer(1,    1, 50, 1, 0, 0);   // same, with stalls
    run_layer(1024, 2, 20, 3, 0, 0);   // fills the half exactly; swap after a long wait
  endtask
 
  // 2. N_T = 1: one block, one swap; fails unless the block reads back right and the loader returns to L_IDLE (s_ready low).
  task automatic test_one_block();
    run_layer(37,  1, 0,  1, 0, 0);
    run_layer(100, 1, 30, 0, 0, 0);
  endtask
 
  // 3. N_T = 3, swap as soon as each block is ready; fails if any block reads back wrong or CURRENT and NEXT cross.
  task automatic test_three_blocks_fast_swap();
    run_layer(64,  3, 0,  0, 0, 0);
    run_layer(200, 3, 25, 0, 0, 0);
  endtask
 
  // 4. Parameter words with every field at min and max, including a negative bias; fails if any cur_* or nxt_bias field differs.
  task automatic test_param_fields();
    run_layer(16, 2, 0,  1, 0, 1);
    run_layer(8,  3, 10, 0, 0, 1);
    run_layer(5,  8, 0,  0, 0, 1);   // eight blocks: every field pattern lands in every channel
  endtask
 
  // 5. Extra words queued after the final block; fails if s_ready rises or any extra word is accepted.
  task automatic test_no_extra_words();
    int total_before;
    run_layer(12, 1, 0, 0, 0, 0);
    total_before = mon_total;
    for (int i = 0; i < 20; i++) src_push({$urandom, $urandom}, 1'b0);
    repeat (60) begin
      @(negedge clk);
      if (s_ready !== 1'b0) $fatal(1, "s_ready rose with no layer running");
    end
    chk_int("extra words accepted", mon_total, total_before);
    src_flush();
    reset_dut();
  endtask
 
  // 6. Stream offered before start; fails if any word is accepted before start.
  task automatic test_stream_before_start();
    run_layer(24, 2, 0, 0, 50, 0);   // stream queued, 50 idle cycles, then start
  endtask
 
  // Rule 5. rst in the middle of a weight block, then a clean layer; fails unless the clean layer reads back exactly.
  task automatic test_reset_midway();
    // reset in the middle of the weight words
    launch_layer(40, 2, 20, 0);
    pulse_start();
    wait_words(8 + 15);
    @(negedge clk); rst = 1'b1; src_flush();
    repeat (3) @(negedge clk);
    rst = 1'b0;
    @(negedge clk);
    if (s_ready !== 1'b0 || nxt_valid !== 1'b0 || active !== 1'b0)
      $fatal(1, "not idle after reset (s_ready=%b nxt_valid=%b active=%b)", s_ready, nxt_valid, active);
    run_layer(17, 3, 10, 0, 0, 0);
 
    // reset while a complete block is waiting for its swap
    launch_layer(16, 2, 0, 0);
    pulse_start();
    wait_nxt_valid();
    rst = 1'b1; src_flush();
    repeat (3) @(negedge clk);
    rst = 1'b0;
    @(negedge clk);
    if (s_ready !== 1'b0 || nxt_valid !== 1'b0 || active !== 1'b0)
      $fatal(1, "not idle after reset in hold (s_ready=%b nxt_valid=%b active=%b)",
             s_ready, nxt_valid, active);
    run_layer(23, 2, 0, 1, 0, 0);
  endtask
 
  // Random. 200 layers, K 1..1,024, N_T 1..8, random tvalid gaps and swap delay; fails on any readback mismatch or assertion.
  task automatic test_random();
    int kk, nt, gap, sm, sel, gi, pre, xt;
    int gaps [4] = '{0, 10, 50, 80};
    for (int i = 0; i < 200; i++) begin
      sel = $urandom_range(7, 0);
      case (sel)
        0:       kk = 1;
        1:       kk = 1024;
        2:       kk = $urandom_range(9, 1);
        default: kk = $urandom_range(1024, 1);
      endcase
      nt  = $urandom_range(8, 1);
      gi  = $urandom_range(3, 0);
      gap = gaps[gi];
      sm  = $urandom_range(2, 0);
      pre = $urandom_range(3, 0);
      xt  = $urandom_range(3, 0);
      run_layer(kk, nt, gap, sm, pre, (xt == 0));
    end
  endtask
 
endmodule