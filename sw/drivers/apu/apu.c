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

// Gives an unsigned long with only bit nr set
// macro: BIT(nr)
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

	// Allocates kernel memory filled with zeros, freed automatically when the device is removed. NULL on error
	// void *devm_kzalloc(struct device *dev, size_t size, gfp_t gfp);
	apu = devm_kzalloc(dev, sizeof(*apu), GFP_KERNEL);
	if (!apu)
		return -ENOMEM;

	// Reserves memory region index of the device and maps it, unmapped automatically when the device is removed. ERR_PTR() on error
	// void __iomem *devm_platform_ioremap_resource(struct platform_device *pdev,
	//                                              unsigned int index);
	apu->regs = devm_platform_ioremap_resource(pdev, 0);
	// Tells whether a pointer holds an error code instead of an address
	// bool IS_ERR(const void *ptr);
	if (IS_ERR(apu->regs))
		// Returns the negative error code held by a pointer
		// long PTR_ERR(const void *ptr);
		return PTR_ERR(apu->regs);

	/* Without a user, Linux may turn the clock of the PL off at boot */
	// Gets the clock id of the device and turns it on, turned off automatically when the device is removed. ERR_PTR() on error
	// struct clk *devm_clk_get_enabled(struct device *dev, const char *id);
	clk = devm_clk_get_enabled(dev, NULL);
	if (IS_ERR(clk))
		// Prints the error message, except for -EPROBE_DEFER, and returns err
		// int dev_err_probe(const struct device *dev, int err, const char *fmt, ...);
		return dev_err_probe(dev, PTR_ERR(clk), "cannot enable the clock\n");

	// Stores a pointer to the private data of the driver in the device
	// void platform_set_drvdata(struct platform_device *pdev, void *data);
	platform_set_drvdata(pdev, apu);

	// Reads a 32-bit register, ordered after the accesses before it
	// macro: readl(addr)
	status = readl(apu->regs + APU_STATUS);
	control = readl(apu->regs + APU_CONTROL);
	// Prints an information message prefixed with the name of the driver and of the device
	// macro: dev_info(dev, fmt, ...)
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

// Exports the table of the devices the module handles, so that it can be loaded automatically
// macro: MODULE_DEVICE_TABLE(type, name)
MODULE_DEVICE_TABLE(of, apu_of_match);

static struct platform_driver apu_driver = {
	.probe = apu_probe,
	.remove = apu_remove,
	.driver = {
		.name = "apu",
		.of_match_table = apu_of_match,
	},
};

// Defines the init and exit functions of the module, which register and unregister the platform driver
// macro: module_platform_driver(__platform_driver)
module_platform_driver(apu_driver);

// Stores the description of the module, shown by modinfo
// macro: MODULE_DESCRIPTION(_description)
MODULE_DESCRIPTION("Audio Processing Unit driver");
// Stores the license of the module; without a GPL-compatible one the kernel refuses the GPL-only symbols
// macro: MODULE_LICENSE(_license)
MODULE_LICENSE("GPL");
