-- oranger speaks kipp on its own socket, so its lines pass through as they are,
-- and requests to oranger/* go down the same connection.
source { name = "oranger", sock = "$XDG_RUNTIME_DIR/oranger.sock",
         retains = {"focus", "tag/*", "title/*", "app/*", "client/*", "dim/*", "nightlight", "stayawake", "lock"}, takes = "oranger/*" }
