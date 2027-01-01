// SPDX-License-Identifier: GPL-2.0
/*
 * apu.c - Linux driver of the Audio Processing Unit (APU)
 *
 * For now it only maps the registers of the APU and reads its status at
 * probe. The steps that follow are in APU_Project/apu-driver.md of the
 * tutorial repository.
 *
 * The APU has no version register yet (#58), so probe cannot check it.
 */

#include <linux/bits.h>
#include <linux/clk.h>
#include <linux/io.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/platform_device.h>

/* Byte offsets in the window of the APU, as in sw/lib/apu/apu.h */
#define APU_STATUS 0x0
#define APU_CONTROL 0x4

#define APU_STATUS_BUSY BIT(1)
#define APU_STATUS_NEW_GRAIN BIT(2)

/**
 * struct apu_device - state of one APU
 * @regs: the window of the APU, mapped in the kernel address space
 */
struct apu_device {
	void __iomem *regs;
};

/**
 * apu_probe() - take the APU described by a node of the device tree
 * @pdev: the platform device the kernel created from the node
 *
 * Maps the window of the APU, keeps its clock on and prints the status.
 * Everything is released by devm when the driver is removed.
 *
 * Return: 0 on success, a negative error code otherwise.
 */
static int apu_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct apu_device *apu;
	struct clk *clk;
	u32 status;
	u32 control;

	apu = devm_kzalloc(dev, sizeof(*apu), GFP_KERNEL);
	if (!apu)
		return -ENOMEM;

	apu->regs = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(apu->regs))
		return PTR_ERR(apu->regs);

	/* Without a user, Linux may turn the clock of the PL off at boot */
	clk = devm_clk_get_enabled(dev, NULL);
	if (IS_ERR(clk))
		return dev_err_probe(dev, PTR_ERR(clk), "cannot enable the clock\n");

	platform_set_drvdata(pdev, apu);

	status = readl(apu->regs + APU_STATUS);
	control = readl(apu->regs + APU_CONTROL);
	dev_info(dev, "status 0x%08x (busy %d, new grain %d), control 0x%08x\n",
		 status, !!(status & APU_STATUS_BUSY),
		 !!(status & APU_STATUS_NEW_GRAIN), control);

	return 0;
}

/**
 * apu_remove() - release the APU
 * @pdev: the platform device of the APU
 *
 * Nothing to do by hand: devm releases the mapping and the clock.
 */
static void apu_remove(struct platform_device *pdev)
{
	dev_info(&pdev->dev, "removed\n");
}

static const struct of_device_id apu_of_match[] = {
	{ .compatible = "xlnx,APU-0.1" },
	{ }
};
MODULE_DEVICE_TABLE(of, apu_of_match);

static struct platform_driver apu_driver = {
	.probe = apu_probe,
	.remove = apu_remove,
	.driver = {
		.name = "apu",
		.of_match_table = apu_of_match,
	},
};
module_platform_driver(apu_driver);

MODULE_DESCRIPTION("Audio Processing Unit driver");
MODULE_LICENSE("GPL");
