// tb_ub: unit bench for ub.
//
// DUT          rtl/ctrl/ub/ub.sv, AW = 13
// Reference    a plain array of 8,192 x 64 bits in the bench, written in step with the DUT,
//              and a model write pointer. Every read is checked exactly RD_LAT cycles later.
// Assertions   the model write pointer never passes 8,192. rd_data is not X, RD_LAT cycles
//              after reading an address that was written.
// Must hit     address 0 and 8,191 written and read; reads on consecutive cycles; the same
//              address read twice in a row; wr_rst in the middle of a fill.
// Done when    every task below passes and synthesized alone ub shows 16 RAMB36E1.
// Spec         docs/verification.md, section 6.3. docs/architecture.md, section 6.3.
//
// Each test in the plan is a task below; the initial block runs them in order.
// Bench rules: docs/verification.md, section 2.


module tb_ub;
  import tb_pkg::*;

  localparam int AW     = 13;
  localparam int RD_LAT = 2;
  localparam int DEPTH  = 1 << AW;

  logic          clk = 1'b0;
  logic          rst;
  logic          wr_rst;
  logic          wr_valid;
  logic [63:0]   wr_data;
  logic [AW-1:0] rd_addr;
  logic [63:0]   rd_data;

  always #5 clk = ~clk;

  ub #(.AW(AW)) dut (.*);

  // ------------------------------------------------------------
  // Behavioral reference model
  // ------------------------------------------------------------

  logic [63:0] expected_mem [0:DEPTH-1];

  logic [63:0] expected_rd_data [0:RD_LAT-1];
  logic [AW-1:0] expected_rd_addr [0:RD_LAT-1];

  bit rd_valid [0:RD_LAT-1];

  int unsigned expected_wr_ptr;

  // Reference write pointer and memory.
  always_ff @(posedge clk) begin
    if (rst || wr_rst) begin
      expected_wr_ptr <= 0;
    end
    else if (wr_valid) begin
      if (expected_wr_ptr >= DEPTH) begin
        $fatal(1, "ub testbench: write beyond address 8191");
      end
      else begin
        expected_mem[expected_wr_ptr] <= wr_data;
        expected_wr_ptr <= expected_wr_ptr + 1;
      end
    end
  end

  // Reference read pipeline.
  // Stage 0 models the memory read register.
  // Stage 1 models the output register.
  always_ff @(posedge clk) begin

    expected_rd_data[0] <= expected_mem[rd_addr];
    expected_rd_addr[0] <= rd_addr;

    rd_valid[0] <= !rst && (expected_wr_ptr > int'(rd_addr));

    for (int i = 1; i < RD_LAT; i++) begin
      expected_rd_data[i] <= expected_rd_data[i-1];
      expected_rd_addr[i] <= expected_rd_addr[i-1];
      rd_valid[i] <= rd_valid[i-1];
    end
  end

  // Compare the DUT against the reference model.
  // Checking on the falling edge avoids NBA scheduling races.
  always @(negedge clk) begin
    if (rd_valid[RD_LAT-1]) begin

      if ($isunknown(rd_data)) begin
        $fatal(1,
          "ub read at address %0d returned X/Z",
          expected_rd_addr[RD_LAT-1]);
      end

      if (rd_data !== expected_rd_data[RD_LAT-1]) begin
        $fatal(1,
          "ub read at address %0d: got %h, expected %h",
          expected_rd_addr[RD_LAT-1],
          rd_data,
          expected_rd_data[RD_LAT-1]);
      end
    end
  end

  // ------------------------------------------------------------
  // Helper tasks
  // ------------------------------------------------------------

  // Reset the write pointer.
  task automatic apply_reset();
    @(negedge clk);
    rst = 1'b1;
    wr_rst = 1'b0;
    wr_valid = 1'b0;

    @(negedge clk);
    rst = 1'b0;
  endtask

  // Write one word at the current write pointer.
  task automatic write_word(input logic [63:0] data);
    @(negedge clk);
    wr_valid = 1'b1;
    wr_data = data;
    wr_rst = 1'b0;
    rst = 1'b0;

    @(negedge clk);
    wr_valid = 1'b0;
  endtask

  // Pulse wr_rst to return the write pointer to zero.
  task automatic reset_write_pointer();
    @(negedge clk);
    wr_rst = 1'b1;
    wr_valid = 1'b0;

    @(negedge clk);
    wr_rst = 1'b0;
  endtask

  // Read one address and allow the two-stage pipeline to complete.
  task automatic read_word(input logic [AW-1:0] address);
    @(negedge clk);
    rd_addr = address;

    repeat (RD_LAT) @(negedge clk);
  endtask

  // Allow outstanding reads to finish before changing test phases.
  task automatic drain_read_pipeline();
    repeat (RD_LAT) @(negedge clk);
  endtask

  // ------------------------------------------------------------
  // Test 1: Fill and read all addresses
  // ------------------------------------------------------------

  task automatic test_fill_and_read_all();
    logic [63:0] pattern;

    $display("TEST 1: fill and read all 8192 addresses");

    apply_reset();

    // Fill the entire memory.
    for (int i = 0; i < DEPTH; i++) begin
      pattern = 64'hA500_0000_0000_0000 | 64'(i);
      write_word(pattern);
    end

    if (expected_wr_ptr != DEPTH)
      $fatal(1, "TEST 1: incorrect write pointer");

    // Read every address back.
    for (int i = 0; i < DEPTH; i++) begin
      read_word(AW'(i));
    end

    drain_read_pipeline();

    cover_hit("addr0_written");
    cover_hit("addr8191_written");
    cover_hit("addr0_read");
    cover_hit("addr8191_read");

    $display("TEST 1 PASS");
  endtask

  // ------------------------------------------------------------
  // Test 2: FSM-style base + k addressing
  // ------------------------------------------------------------

  task automatic test_fsm_pattern();
    int unsigned bases [0:4];
    int unsigned lengths [0:4];

    $display("TEST 2: FSM base + k read pattern");

    bases[0] = 0;
    bases[1] = 17;
    bases[2] = 1024;
    bases[3] = 4090;
    bases[4] = 8180;

    lengths[0] = 32;
    lengths[1] = 64;
    lengths[2] = 128;
    lengths[3] = 64;
    lengths[4] = 12;

    // The memory was filled in test 1.
    // Read consecutive words from several different base addresses.
    for (int section = 0; section < 5; section++) begin
      for (int k = 0; k < int'(lengths[section]); k++) begin
        read_word(AW'(bases[section] + k));
      end

      drain_read_pipeline();
    end

    $display("TEST 2 PASS");
  endtask

  // ------------------------------------------------------------
  // Test 3: wr_rst halfway through a fill
  // ------------------------------------------------------------

  task automatic test_wr_rst_midfill();
    logic [63:0] pattern;

    $display("TEST 3: wr_rst halfway through fill");

    apply_reset();

    // Begin filling the memory with the first image.
    for (int i = 0; i < 100; i++) begin
      pattern = 64'h1111_0000_0000_0000 | 64'(i);
      write_word(pattern);
    end

    if (expected_wr_ptr != 100)
      $fatal(1, "TEST 3: write pointer incorrect before wr_rst");

    // Assert wr_rst and wr_valid together.
    // wr_rst must win, so this word must be dropped.
    @(negedge clk);
    wr_rst = 1'b1;
    wr_valid = 1'b1;
    wr_data = 64'hDEAD_DEAD_DEAD_DEAD;

    @(negedge clk);
    wr_rst = 1'b0;
    wr_valid = 1'b0;

    if (expected_wr_ptr != 0)
      $fatal(1, "TEST 3: wr_rst did not reset write pointer");

    // Refill with a different image, starting at address zero.
    for (int i = 0; i < DEPTH; i++) begin
      pattern = 64'hBBBB_0000_0000_0000 | 64'(i);
      write_word(pattern);
    end

    if (expected_wr_ptr != DEPTH)
      $fatal(1, "TEST 3: second fill did not reach address 8191");

    // Verify that the second image replaced the first image.
    for (int i = 0; i < DEPTH; i++) begin
      read_word(AW'(i));
    end

    drain_read_pipeline();

    cover_hit("wr_rst_midfill");

    $display("TEST 3 PASS");
  endtask

  // ------------------------------------------------------------
  // Test 4: New read address every cycle
  // ------------------------------------------------------------

  task automatic test_addr_every_cycle();
    $display("TEST 4: consecutive read addresses");

    // Read every address without inserting idle cycles.
    // The checker verifies the two-cycle read latency.
    for (int i = 0; i < DEPTH; i++) begin
      @(negedge clk);
      rd_addr = AW'(i);
    end

    drain_read_pipeline();

    // Read the same address twice in a row.
    @(negedge clk);
    rd_addr = AW'(1234);

    @(negedge clk);
    rd_addr = AW'(1234);

    drain_read_pipeline();

    cover_hit("consecutive_reads");
    cover_hit("same_address_twice");

    $display("TEST 4 PASS");
  endtask

  // ------------------------------------------------------------
  // Test 5: rst during a fill
  // ------------------------------------------------------------

  task automatic test_reset_midway();
    logic [63:0] pattern;

    $display("TEST 5: rst during fill");

    apply_reset();

    // Begin writing the first image.
    for (int i = 0; i < 200; i++) begin
      pattern = 64'h2222_0000_0000_0000 | 64'(i);
      write_word(pattern);
    end

    if (expected_wr_ptr != 200)
      $fatal(1, "TEST 5: write pointer incorrect before reset");

    // Assert synchronous reset during the fill.
    apply_reset();

    if (expected_wr_ptr != 0)
      $fatal(1, "TEST 5: reset did not clear write pointer");

    // Write a complete replacement image.
    for (int i = 0; i < DEPTH; i++) begin
      pattern = 64'hCCCC_0000_0000_0000 | 64'(i);
      write_word(pattern);
    end

    if (expected_wr_ptr != DEPTH)
      $fatal(1, "TEST 5: clean fill did not reach address 8191");

    // Read the replacement image.
    for (int i = 0; i < DEPTH; i++) begin
      read_word(AW'(i));
    end

    drain_read_pipeline();

    $display("TEST 5 PASS");
  endtask

  // ------------------------------------------------------------
  // Test 6: Random write and read testing
  // ------------------------------------------------------------

  task automatic test_random();
    int unsigned random_value;
    logic [63:0] random_data;

    $display("TEST 6: 50000 random write cycles and 50000 random reads");

    apply_reset();

    // Random write phase.
    // Random gaps are inserted by randomly choosing wr_valid.
    // When the memory fills, reset the pointer and continue.
    for (int i = 0; i < 50000; i++) begin

      if (expected_wr_ptr >= DEPTH) begin
        reset_write_pointer();
      end

      random_value = $urandom();

      @(negedge clk);

      if (random_value[0]) begin
        wr_valid = 1'b1;
        random_data = {$urandom, $urandom};
        wr_data = random_data;
      end
      else begin
        wr_valid = 1'b0;
      end

      wr_rst = 1'b0;
      rst = 1'b0;

      @(negedge clk);
      wr_valid = 1'b0;
    end

    // Ensure every address has valid data before reading.
    while (expected_wr_ptr < DEPTH) begin
      random_data = {$urandom, $urandom};
      write_word(random_data);
    end

    if (expected_wr_ptr != DEPTH)
      $fatal(1, "TEST 6: final random fill incomplete");

    // Random read phase.
    // No writes occur during this phase.
    for (int i = 0; i < 50000; i++) begin
      random_value = $urandom_range(0, DEPTH-1);

      @(negedge clk);
      rd_addr = AW'(random_value);
    end

    drain_read_pipeline();

    $display("TEST 6 PASS");
  endtask

  // ------------------------------------------------------------
  // Main test sequence
  // ------------------------------------------------------------

  initial begin
    rst = 1'b0;
    wr_rst = 1'b0;
    wr_valid = 1'b0;
    wr_data = '0;
    rd_addr = '0;

    void'(get_seed());

    cover_declare("addr0_written");
    cover_declare("addr8191_written");
    cover_declare("addr0_read");
    cover_declare("addr8191_read");
    cover_declare("consecutive_reads");
    cover_declare("same_address_twice");
    cover_declare("wr_rst_midfill");

    test_fill_and_read_all();
    test_fsm_pattern();
    test_wr_rst_midfill();
    test_addr_every_cycle();
    test_reset_midway();
    test_random();

    finish_pass();
  end

endmodule
