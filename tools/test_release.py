import unittest
from release import bump

class Versions(unittest.TestCase):
    def test_patch(self):
        self.assertEqual(bump('version: 1.2.9+40\n'), 'version: 1.2.10+41\n')

    def test_invalid(self):
        with self.assertRaises(ValueError):
            bump('version: 1.2.9')
