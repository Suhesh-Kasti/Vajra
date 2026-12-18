#!/usr/bin/env python3
"""Generate Schizo.flo for LlamaLab Automate (flow beginning -> root shell)."""
import sys
sys.path.insert(0, '/data/data/com.termux/files/home/automate-flo')

from automate_flo import FlowBeginning, ToastShow, write_flow
from automate_flo.base import Action, VariableExpr

SHELL_TYPE_ID = 1180  # com.llamalab.automate.stmt.ShellCommandSuperuser


class ShellCommandSuperuser(Action):
    type_id = SHELL_TYPE_ID

    def __init__(self, stmt_id, command=None, work_dir=None,
                 var_stdout=None, var_stderr=None, var_exit_code=None,
                 cell_x=0, cell_y=0, on_complete=None):
        super().__init__(stmt_id, cell_x, cell_y, on_complete)
        self.command = command
        self.work_dir = work_dir
        self.var_stdout = var_stdout
        self.var_stderr = var_stderr
        self.var_exit_code = var_exit_code

    def write_fields(self, writer):
        super().write_fields(writer)
        writer.write_object(writer.wrap_str(self.command))
        writer.write_object(writer.wrap_str(self.work_dir))
        writer.write_object(VariableExpr(self.var_stdout) if self.var_stdout else None)
        writer.write_object(VariableExpr(self.var_stderr) if self.var_stderr else None)
        writer.write_object(VariableExpr(self.var_exit_code) if self.var_exit_code else None)

    def describe(self):
        return f"ShellCommandSuperuser(id={self.stmt_id})"


COMMAND = (
    "sh -c '"
    "export PATH=/data/data/com.termux/files/usr/bin:$PATH; "
    "export LD_LIBRARY_PATH=/data/data/com.termux/files/usr/lib; "
    "export HOME=/data/data/com.termux/files/home; "
    "export PREFIX=/data/data/com.termux/files/usr; "
    "export TMPDIR=/data/data/com.termux/files/usr/tmp; "
    "export TMUX_TMPDIR=/data/data/com.termux/files/usr/tmp; "
    "cd /data/data/com.termux/files/home; "
    "bash mitm.sh start"
    "'"
)


def main():
    begin = FlowBeginning(stmt_id=1, title='Schizo MITM')
    shell = ShellCommandSuperuser(stmt_id=2, command=COMMAND, cell_y=6)
    toast = ToastShow(stmt_id=3, message='Schizo: command finished', cell_y=12)
    begin.on_complete = shell
    shell.on_complete = toast
    data = write_flow([begin, shell, toast], next_id=3)
    out = '/data/data/com.termux/files/home/Schizo.flo'
    with open(out, 'wb') as f:
        f.write(data)
    print('wrote', out, len(data), 'bytes')


if __name__ == '__main__':
    main()
