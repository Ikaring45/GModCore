"""Run with python -B Tools/ContentPack/test_convert_to_stored.py."""
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest import mock
import zipfile


spec = importlib.util.spec_from_file_location(
    "stored_converter", Path(__file__).with_name("Convert-ToStoredContentPack.py")
)
converter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(converter)


class StoredConversionTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.source = self.folder / "input.zip"
        self.destination = self.folder / "output.zip"
        self.files = {"manifest.json": b"{}", "maps/test.bsp": b"data" * 128}
        with zipfile.ZipFile(self.source, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for name, data in self.files.items():
                archive.writestr(name, data)

    def test_interrupted_copy_cleans_up_and_allows_retry(self):
        copy = converter.shutil.copyfileobj

        def interrupt(reader, writer, length):
            self.assertFalse(self.destination.exists())
            if reader.name == "maps/test.bsp":
                raise OSError("simulated interrupted copy")
            copy(reader, writer, length)

        with mock.patch.object(converter.shutil, "copyfileobj", interrupt):
            with self.assertRaisesRegex(OSError, "interrupted"):
                converter.convert(self.source, self.destination)
        self.assertEqual(list(self.folder.iterdir()), [self.source])
        converter.convert(self.source, self.destination)
        with zipfile.ZipFile(self.destination) as output:
            self.assertEqual(output.namelist(), list(self.files))
            for name, data in self.files.items():
                self.assertEqual(output.getinfo(name).compress_type, zipfile.ZIP_STORED)
                self.assertEqual(output.read(name), data)

    def test_never_replaces_concurrent_or_existing_destination(self):
        copy = converter.shutil.copyfileobj

        def competing_writer(reader, writer, length):
            if reader.name == "maps/test.bsp":
                self.destination.write_bytes(b"other output")
            copy(reader, writer, length)

        with mock.patch.object(converter.shutil, "copyfileobj", competing_writer):
            with self.assertRaises(FileExistsError):
                converter.convert(self.source, self.destination)
        with self.assertRaises(FileExistsError):
            converter.convert(self.source, self.destination)
        self.assertEqual(self.destination.read_bytes(), b"other output")
        self.assertEqual(set(self.folder.iterdir()), {self.source, self.destination})


if __name__ == "__main__":
    unittest.main()
