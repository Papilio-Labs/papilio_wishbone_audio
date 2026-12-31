create_clock -name clk27 -period 37.037 [get_ports {clk_27mhz}]
create_clock -name pix -period 13.468 [get_nets {ext_hdmi.u_video.pix_clk}]
create_clock -name serial -period 2.694 [get_nets {ext_hdmi.u_video.pix_clk_5x}]
