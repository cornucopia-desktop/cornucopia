# libsc2fields

The fields memfd and its inbox, both sides behind one C header (`src/sc2_fields.h`, Odin binding
`src/sc2_fields.odin`): an app writes fields and takes inbox lines, a reader in another process reads the
fields and writes the inbox. libsc2ui links it; an app opts in with `uses_fields`.

    figlibs/libsc2fields/build.sh
