# SPDX-License-Identifier: Apache-2.0
# plantimestamp() counts in seconds, so two test runs can get the same value. A run of this
# module between them makes sure that the second one is a later plan.
resource "terraform_data" "wait" {
  provisioner "local-exec" {
    command = "sleep 1.1"
  }
}
