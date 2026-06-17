#!/usr/local/autopkg/python
# Created 01/16/24; NRJA
# Updated 02/20/24; NRJA
# Updated 03/19/24; NRJA
################################################################################################
# License Information
################################################################################################
#
# Copyright 2026 Iru, Inc.
#
# Permission is hereby granted, free of charge, to any person obtaining a copy of this
# software and associated documentation files (the "Software"), to deal in the Software
# without restriction, including without limitation the rights to use, copy, modify, merge,
# publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons
# to whom the Software is furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all copies or
# substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED,
# INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR
# PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE
# FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
# OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
# DEALINGS IN THE SOFTWARE.
#
################################################################################################

#################
##### ABOUT #####
#################

"""Deprecation shim: KAPPA has been renamed to IOTA (Iru Orchestration Tool for AutoPkg).

Re-exports the IOTA processor under the legacy "KAPPA" name so existing AutoPkg recipes and
overrides that reference "io.kandji.kappa/KAPPA" continue to load. Importing this module emits
a "FutureWarning" -- per PEP 565, the category meant for end users, as opposed to
"DeprecationWarning", which is aimed at developers and hidden by default. Slated for removal
in a future major version."""

#######################
####### IMPORTS #######
#######################

import sys
import warnings
from pathlib import Path

sys.path.append(Path(__file__).parent.as_posix())
from IOTA import IOTA

__all__ = ["KAPPA"]

warnings.warn(
    "The 'KAPPA' processor has been renamed to 'IOTA' (Iru Orchestration Tool for AutoPkg). "
    "Update recipes and overrides to use 'com.iru.iota/IOTA'; the 'io.kandji.kappa/KAPPA' alias "
    "is deprecated and will be removed in a future major version.",
    FutureWarning,
    stacklevel=2,
)


# AutoPkg resolves the processor via getattr(module, "KAPPA"); subclass so the
# legacy name resolves to a real class named "KAPPA".
class KAPPA(IOTA):
    """Deprecated alias for IOTA; retained for legacy io.kandji.kappa recipes."""


##############
#### BODY ####
##############

if __name__ == "__main__":
    processor = KAPPA()
    processor.execute_shell()
