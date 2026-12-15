import py_compile
import glob

def test_python_syntax():
    for file in glob.glob("*.py"):
        py_compile.compile(file, doraise=True)