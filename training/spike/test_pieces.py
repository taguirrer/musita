"""python -m unittest test_pieces    (no model or recordings needed)"""

import unittest

import numpy as np

import pieces


def speech(*seconds):
    """Noise for speech, and near silence: talk, pause, talk, pause..."""
    random = np.random.default_rng(0)
    return np.concatenate([random.normal(0, 0.1 if i % 2 == 0 else 0.0005, int(s * pieces.RATE))
                           for i, s in enumerate(seconds)]).astype(np.float32)


class Cuts(unittest.TestCase):
    def test_short_audio_is_left_whole(self):
        self.assertEqual(pieces.cuts(speech(29)), [])

    def test_cuts_in_the_middle_of_the_longest_pause(self):
        self.assertEqual([round(c / pieces.RATE, 1) for c in pieces.cuts(speech(17, 0.4, 5, 1, 15))], [22.9])

    def test_no_piece_is_too_long(self):
        audio = speech(*[2.5, 0.3] * 40)
        sizes = np.diff([0, *pieces.cuts(audio), len(audio)]) / pieces.RATE
        self.assertLessEqual(sizes.max(), 30)
        self.assertGreaterEqual(sizes.min(), 5)

    def test_never_cuts_a_word(self):
        self.assertIsNone(pieces.cuts(speech(33, 6)))


class Share(unittest.TestCase):
    def test_keeps_the_text_as_written(self):
        self.assertEqual(pieces.share("Hola, Ana. ¿Qué tal estás? Yo bien.", ["hola ana", "qué tal estás yo bien"]),
                         ["Hola, Ana.", "¿Qué tal estás? Yo bien."])

    def test_a_fixed_word_goes_where_it_was_misheard(self):
        text = "Ayer hablé un rato largo con Mathieu y HubSpot no iba nada bien"
        self.assertEqual(pieces.share(text, ["ayer hablé un rato largo con Matías", "y Javespot no iba nada bien"]),
                         ["Ayer hablé un rato largo con Mathieu", "y HubSpot no iba nada bien"])
        self.assertEqual(pieces.share(text, ["ayer hablé un rato largo con Matías y", "Javespot no iba nada bien"]),
                         ["Ayer hablé un rato largo con Mathieu y", "HubSpot no iba nada bien"])

    def test_leaves_out_what_is_not_certain(self):
        # A fix on each side of the cut, or a word that was heard in neither.
        text = "ayer hablé un rato largo con Mathieu HubSpot no iba nada bien"
        self.assertEqual(pieces.share(text, ["ayer hablé un rato largo con Matías", "Javespot no iba nada bien"]), [None, None])
        self.assertEqual(pieces.share(text, ["ayer hablé un rato largo con", "no iba nada bien"]), [None, None])

    def test_one_doubtful_cut_spares_the_other_pieces(self):
        self.assertEqual(pieces.share("uno dos tres equis cuatro cinco seis siete ocho nueve",
                                      ["uno dos tres", "cuatro cinco seis", "siete ocho nueve"]),
                         [None, None, "siete ocho nueve"])

    def test_leaves_out_a_piece_that_says_something_else(self):
        self.assertEqual(pieces.share("uno dos tres cuatro a b c d e cinco", ["uno dos tres cuatro", "x y z v w cinco"]),
                         ["uno dos tres cuatro", None])


class Split(unittest.TestCase):
    def test_only_long_dictations_are_heard(self):
        short, long = speech(10), speech(20, 1, 15)
        out = pieces.split([(short, "corto"), (long, "uno dos tres cuatro"), (speech(33, 6), "sin pausa")],
                           lambda audio: ["uno dos", "tres cuatro"][:len(audio)])
        self.assertEqual([[t for _, t in p] for p in out], [["corto"], ["uno dos", "tres cuatro"], []])
        self.assertEqual(sum(len(a) for a, _ in out[1]), len(long))


if __name__ == "__main__":
    unittest.main()
