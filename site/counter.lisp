(in-package #:fluxion.site)

(defcomponent counter
  :id "counter"
  :slots ((n :cell t :initform 0 :accessor value))
  :render
  (spinneret:with-html-string
    (:div :id "counter"
      (:output :aria-live "polite" (princ-to-string (value self)))
      (:button :data-on-click "/action/counter/add" "Add one"))))

(defaction counter :add (self)
  (with-transaction (incf (value self)))
  nil)
