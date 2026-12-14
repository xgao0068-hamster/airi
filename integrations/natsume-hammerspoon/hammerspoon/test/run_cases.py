"""运行一个 Python 白盒文件，保留它自己的入口和退出码。unittest 的失败在发生时写进 CI 日志。"""
import os
import runpy
import sys
import unittest


class ImmediateResult(unittest.TextTestResult):
    def report(self, entry):
        case, detail = entry
        self.stream.writeln(str(case))
        self.stream.writeln(detail)
        self.stream.flush()

    def addFailure(self, test, err):
        super().addFailure(test, err)
        self.report(self.failures[-1])

    def addError(self, test, err):
        super().addError(test, err)
        self.report(self.errors[-1])

    def addSubTest(self, test, subtest, err):
        super().addSubTest(test, subtest, err)
        if err is not None:
            entries = self.failures if issubclass(err[0], test.failureException) else self.errors
            self.report(entries[-1])


if __name__ == "__main__":
    unittest.TextTestRunner.resultclass = ImmediateResult
    del sys.argv[0]
    runpy.run_path(os.path.abspath(sys.argv[0]), run_name="__main__")
