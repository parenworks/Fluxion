(asdf:defsystem "fieldnotes"
  :description "A minimal Fluxion application."
  :depends-on ("fluxion/hunchentoot")
  :components ((:file "main")))

(asdf:defsystem "fieldnotes/board"
  :description "A collaborative task board with a shared SQLite projection."
  :depends-on ("fieldnotes" "fluxion/db-sqlite" "fluxion/db-reactive")
  :components ((:file "board")))
