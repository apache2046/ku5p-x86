// One 32-character packet slot per 720p line. Four 48 kHz stereo frames fit
// in an audio sample packet. The sixteen-frame queue also covers metadata.
module hdmi_packets (
    input logic pix, rst, prepare_packet, payload, avi_line, audio_info_line,
    input logic sample_valid,
    input logic [23:0] left, right,
    output logic [8:0] data_bits,
    output logic [6:0][31:0] stats
);
    logic [4:0] written, consumed;
    wire [4:0] queued = written - consumed;
    logic [7:0] block_frame;
    logic [19:0] elapsed, cts;
    logic [5:0] acr_phase;
    logic interval_started, acr_pending, overflow;
    wire use_acr = !avi_line && !audio_info_line && acr_pending;
    wire take_samples = prepare_packet && !avi_line && !audio_info_line && !acr_pending && queued >= 4;
    wire push = sample_valid && (queued < 16 || take_samples);

    logic [23:0] words[3:0][1:0];
    for (genvar i=0; i<4; i++) begin : queue_bank
        logic [47:0] entries[0:3];
        always_ff @(posedge pix)
            if (push && written[1:0] == 2'(i)) entries[written[3:2]] <= {right,left};
        assign {words[i][1],words[i][0]} = entries[consumed[3:2]];
    end
    wire [23:0] asp_header, avi_header, info_header;
    wire [55:0] asp_sub[3:0], avi_sub[3:0], info_sub[3:0];
    wire [1:0] zeros[3:0] = '{default:2'b0};
    audio_sample_packet #(.SAMPLING_FREQUENCY(4'b0010), .WORD_LENGTH(4'b1011)) asp (
        .frame_counter(block_frame), .valid_bit(zeros), .user_data_bit(zeros),
        .audio_sample_word(words), .audio_sample_word_present(4'b1111), .header(asp_header), .sub(asp_sub)
    );
    auxiliary_video_information_info_frame #(.VIDEO_ID_CODE(4), .PICTURE_ASPECT_RATIO(2'b10),
        .RGB_QUANTIZATION_RANGE(2'b10)) avi(.header(avi_header),.sub(avi_sub));
    audio_info_frame info(.header(info_header),.sub(info_sub));

    // N=6144 at 48 kHz. Timestamp 48 *actual* sample intervals in pixel
    // clocks. This tracks either oscillator and avoids rounding 74218.75.
    wire [55:0] acr_sub = {8'h00,8'h18,8'h00,cts[7:0],cts[15:8],4'd0,cts[19:16],8'd0};
    logic [23:0] header;
    logic [55:0] sub[3:0];
    wire [4:0] character;
    packet_assembler ecc(.clk_pixel(pix),.reset(rst),.data_island_period(payload),
        .header,.sub,.packet_data(data_bits),.counter(character));

    always_ff @(posedge pix) begin
        if (rst) begin
            written<=0; consumed<=0; block_frame<=0; overflow<=0;
            acr_phase<=0; elapsed<=0; interval_started<=0; cts<=20'd74219; acr_pending<=0;
            header<=0;
            for (int i=0;i<4;i++) sub[i]<=0;
        end else begin
            if (push) written<=written+1'b1;
            if (sample_valid && !push) overflow<=1;
            if (prepare_packet && use_acr) acr_pending<=0;
            elapsed<=elapsed+1'b1;
            if (sample_valid) begin
                if (acr_phase==47) begin
                    acr_phase<=0;
                    elapsed<=0;
                    if (interval_started) cts<=elapsed+1'b1;
                    interval_started<=1;
                    acr_pending<=1;
                end else acr_phase<=acr_phase+1'b1;
            end
            if (take_samples) begin
                consumed<=consumed+5'd4;
                block_frame<=block_frame==188 ? 0 : block_frame+8'd4;
            end
            if (prepare_packet) begin
                header<=avi_line ? avi_header : audio_info_line ? info_header :
                        use_acr ? 24'h000001 : take_samples ? asp_header : 24'd0;
                for (int i=0;i<4;i++)
                    sub[i]<=avi_line ? avi_sub[i] : audio_info_line ? info_sub[i] :
                            use_acr ? acr_sub : take_samples ? asp_sub[i] : 56'd0;
            end
        end
    end

    // Observe the exact buffered 24-bit payload handed to the BCH encoder.
    // Ignore digital silence in the rolling signatures so software can verify
    // a bounded sound clip bit for bit regardless of idle time on either end.
    logic [31:0] audio_packets, clock_packets, last_cts;
    logic [1:0][31:0] signature, nonzero;
    wire [55:0] observed_sub = sub[character[1:0]];
    always_ff @(posedge pix) begin
        if (rst) begin
            audio_packets<=0; clock_packets<=0; last_cts<=0; signature<='0; nonzero<='0;
        end else if (payload) begin
            if (character==31 && header[7:0]==8'h02) audio_packets<=audio_packets+1'b1;
            if (character==31 && header[7:0]==8'h01) begin
                clock_packets<=clock_packets+1'b1;
                last_cts<={12'd0,sub[0][11:8],sub[0][23:16],sub[0][31:24]};
            end
            if (header[7:0]==8'h02 && character<4)
                for (int ch=0;ch<2;ch++) begin
                    if (observed_sub[ch*24+:24]!=0) begin
                        signature[ch]<={signature[ch][26:0],signature[ch][31:27]} ^ {8'b0,observed_sub[ch*24+:24]};
                        nonzero[ch]<=nonzero[ch]+1'b1;
                    end
                end
        end
    end
    assign stats={nonzero[1],nonzero[0],signature[1],signature[0],{overflow,11'd0,last_cts[19:0]},clock_packets,audio_packets};
endmodule
