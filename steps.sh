# The build steps of each piece, in order. Sourced by build.sh and release.sh.
sc2_app="sc2 libforms libsc2fields libraster libraster/models libshapes libsc2ui libpiece"
oranger_steps="sc2 wlroots libforms libbase16 libshapes libraster liblock libpiece bake oranger"
console_steps="liblock console"
currant_steps="$sc2_app currant"
figer_steps="$sc2_app libterminal figer"
pearuser_steps="$sc2_app libterminal libpearline bake pearuser"
pome_steps="$pearuser_steps pome"  # pearuser for its rust-util-deps
