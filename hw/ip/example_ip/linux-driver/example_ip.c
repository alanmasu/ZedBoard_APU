// SPDX-License-Identifier: GPL-2.0
/*
 * example_ip.c - driver for the example_ip AXI4-Lite peripheral
 *
 * Reads the VERSION and BUILD_ID registers at probe time, refuses hardware
 * of an unknown major version, and exposes the registers in sysfs:
 *   /sys/bus/platform/devices/<address>.example_ip/{version,build_id,scratch}
 */

#include <linux/bits.h>
#include <linux/io.h>
#include <linux/kernel.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>

#define REG_VERSION	0x0
#define REG_BUILD_ID	0x4
#define REG_SCRATCH	0x8

#define VERSION_MAJOR(v)	(((v) >> 24) & 0xff)
#define VERSION_MINOR(v)	(((v) >> 16) & 0xff)
#define VERSION_DIRTY		BIT(1)
#define VERSION_DEV		BIT(0)

/* The only major version of the hardware this driver knows. */
#define SUPPORTED_MAJOR	0

/**
 * struct example_ip - state of one example_ip instance
 * @regs: the register window, mapped from the "reg" property of the node
 */
struct example_ip {
	void __iomem *regs;
};

static ssize_t version_show(struct device *dev, struct device_attribute *attr,
			    char *buf)
{
	struct example_ip *ip = dev_get_drvdata(dev);
	u32 version = readl(ip->regs + REG_VERSION);

	return sysfs_emit(buf, "%u.%u%s%s\n", VERSION_MAJOR(version),
			  VERSION_MINOR(version),
			  (version & VERSION_DEV) ? " dev" : "",
			  (version & VERSION_DIRTY) ? " dirty" : "");
}
static DEVICE_ATTR_RO(version);

static ssize_t build_id_show(struct device *dev, struct device_attribute *attr,
			     char *buf)
{
	struct example_ip *ip = dev_get_drvdata(dev);

	return sysfs_emit(buf, "%08x\n", readl(ip->regs + REG_BUILD_ID));
}
static DEVICE_ATTR_RO(build_id);

static ssize_t scratch_show(struct device *dev, struct device_attribute *attr,
			    char *buf)
{
	struct example_ip *ip = dev_get_drvdata(dev);

	return sysfs_emit(buf, "0x%08x\n", readl(ip->regs + REG_SCRATCH));
}

static ssize_t scratch_store(struct device *dev, struct device_attribute *attr,
			     const char *buf, size_t count)
{
	struct example_ip *ip = dev_get_drvdata(dev);
	u32 value;
	int ret;

	ret = kstrtou32(buf, 0, &value);
	if (ret)
		return ret;
	writel(value, ip->regs + REG_SCRATCH);
	return count;
}
static DEVICE_ATTR_RW(scratch);

static struct attribute *example_ip_attrs[] = {
	&dev_attr_version.attr,
	&dev_attr_build_id.attr,
	&dev_attr_scratch.attr,
	NULL,
};
ATTRIBUTE_GROUPS(example_ip);

/**
 * example_ip_probe() - bind the driver to one example_ip instance
 * @pdev: the platform device created from the device tree node
 *
 * Maps the registers and checks the hardware version: a major version this
 * driver does not know means a different register map, so the device is
 * refused instead of being driven wrongly.
 *
 * Return: 0 on success, a negative error code otherwise.
 */
static int example_ip_probe(struct platform_device *pdev)
{
	struct example_ip *ip;
	u32 version;

	ip = devm_kzalloc(&pdev->dev, sizeof(*ip), GFP_KERNEL);
	if (!ip)
		return -ENOMEM;

	ip->regs = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(ip->regs))
		return PTR_ERR(ip->regs);

	version = readl(ip->regs + REG_VERSION);
	if (VERSION_MAJOR(version) != SUPPORTED_MAJOR) {
		dev_err(&pdev->dev, "hardware version %u.%u, this driver supports only %u.x\n",
			VERSION_MAJOR(version), VERSION_MINOR(version),
			SUPPORTED_MAJOR);
		return -ENODEV;
	}
	if (version & (VERSION_DEV | VERSION_DIRTY))
		dev_warn(&pdev->dev, "development build of the hardware\n");

	platform_set_drvdata(pdev, ip);
	dev_info(&pdev->dev, "example_ip %u.%u, build %08x\n",
		 VERSION_MAJOR(version), VERSION_MINOR(version),
		 readl(ip->regs + REG_BUILD_ID));
	return 0;
}

static const struct of_device_id example_ip_of_match[] = {
	{ .compatible = "example,example-ip-0.1" },
	{ }
};
MODULE_DEVICE_TABLE(of, example_ip_of_match);

static struct platform_driver example_ip_driver = {
	.probe = example_ip_probe,
	.driver = {
		.name = "example_ip",
		.of_match_table = example_ip_of_match,
		.dev_groups = example_ip_groups,
	},
};
module_platform_driver(example_ip_driver);

MODULE_DESCRIPTION("Driver for the example_ip AXI4-Lite peripheral");
MODULE_LICENSE("GPL");
