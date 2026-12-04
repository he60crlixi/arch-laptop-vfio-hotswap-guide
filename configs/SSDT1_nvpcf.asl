/*
 * ASUS ROG Strix G16 (G615LR) RTX 5070 Ti Mobile 140W VFIO SSDT
 *
 * 包含三个关键 ACPI 设备：
 *   1. \_SB.PCI0.ADP1 (ACPI0003): 交流电源适配器，_PSR 恒返回 1（已插电）
 *   2. \_SB.PCI0.BAT0 (PNP0C0A):  虚拟电池，解决笔记本 NVIDIA 驱动 Code 43
 *   3. \_SB.NPCF      (NVDA0820): NVIDIA Platform Controllers and Framework (NVPCF)
 *      从本机主板固件 SSDT29 提取并剥离 EC 依赖，将 RTX 5070 Ti 功耗从 VBIOS 保底 65W
 *      解锁到 115W Base TGP (ACBT = 0x0190 = +50W) + 25W Dynamic Boost (AMAT = 0xC8 = +25W) = 140W。
 *
 * 编译方法：
 *   sudo pacman -S acpica
 *   iasl -p SSDT1 SSDT1_nvpcf.asl
 *   sudo cp SSDT1.aml /var/lib/libvirt/images/SSDT1.dat
 *
 * 注意：不同型号笔记本的 ACBT / AMAT / ATPP / Case 1/3/4 缓冲区可能不同，
 * 请先从自己本机的 /sys/firmware/acpi/tables/SSDT* 中搜索 "NVDA0820" 并用 iasl -d 反编译核对！
 */
DefinitionBlock ("", "SSDT", 1, "BOCHS ", "BXPCSSDT", 0x00000001)
{
    External (\_SB.PCI0, DeviceObj)

    Scope (\_SB.PCI0)
    {
        Device (ADP1)
        {
            Name (_HID, "ACPI0003")
            Name (_UID, Zero)
            Method (_STA, 0, NotSerialized) { Return (0x0F) }
            Method (_PSR, 0, NotSerialized) { Return (One) }
            Name (_PCL, Package (0x01) { \_SB })
        }

        Device (BAT0)
        {
            Name (_HID, EisaId ("PNP0C0A"))
            Name (_UID, Zero)
            Method (_STA, 0, NotSerialized) { Return (0x1F) }
            Method (_BIF, 0, NotSerialized)
            {
                Return (Package (0x0D)
                {
                    0x00000001, 0x00001770, 0x00001770, 0x00000001,
                    0x000039D0, 0x00000258, 0x0000012C, 0x0000003C,
                    0x0000003C, "", "", "LION", ""
                })
            }
            Method (_BST, 0, NotSerialized)
            {
                Return (Package (0x04)
                {
                    0x00000000, 0x00000000, 0x00001770, 0x000039D0
                })
            }
        }
    }

    Scope (\_SB)
    {
        Device (NPCF)
        {
            Name (_HID, "NVDA0820")
            Name (_UID, "NPCF")

            // 单位：1/8 W。0x0190 = 400 -> +50W (65W + 50W = 115W Base TGP)
            Name (ACBT, 0x0190)
            Name (DCBT, Zero)
            // 0 = 开启 AC Dynamic Boost；若想稳跑恒定 115W 可改为 One
            Name (DBAC, Zero)
            Name (DBDC, One)
            // 0xC8 = 200 -> +25W Dynamic Boost (115W + 25W = 140W)
            Name (AMAT, 0xC8)
            Name (AMIT, 0xFFB0)
            Name (ATPP, 0x0168)
            Name (DTPP, Zero)
            Name (DROS, Zero)

            Method (_STA, 0, NotSerialized) { Return (0x0F) }

            Method (_DSM, 4, Serialized)
            {
                If ((Arg0 == ToUUID ("36b49710-2483-11e7-9598-0800200c9a66")))
                {
                    If ((ToInteger (Arg1) != 0x0200))
                    {
                        Return (0x80000001)
                    }

                    Switch (ToInteger (Arg2))
                    {
                        Case (Zero)
                        {
                            // 仅声明支持 sub-func 0..4（纯静态自包含，不访问 EC 寄存器）
                            Return (Buffer (0x04) { 0x1F, 0x00, 0x00, 0x00 })
                        }
                        Case (One)
                        {
                            Return (Buffer (0x0E)
                            {
                                0x20, 0x03, 0x01, 0x00, 0x25, 0x04, 0x05, 0x01,
                                0x01, 0x03, 0x00, 0x00, 0x00, 0xA9
                            })
                        }
                        Case (0x02)
                        {
                            Name (PBD2, Buffer (0x31) { 0x00 })
                            CreateByteField (PBD2, Zero, PTV2)
                            CreateByteField (PBD2, One, PHB2)
                            CreateByteField (PBD2, 0x02, GSB2)
                            CreateByteField (PBD2, 0x03, CTB2)
                            CreateByteField (PBD2, 0x04, NCE2)
                            PTV2 = 0x25
                            PHB2 = 0x05
                            GSB2 = 0x10
                            CTB2 = 0x1C
                            NCE2 = One
                            CreateWordField (PBD2, 0x05, TGPA)
                            CreateWordField (PBD2, 0x07, TGPD)
                            CreateByteField (PBD2, 0x15, PC01)
                            CreateByteField (PBD2, 0x16, PC02)
                            CreateWordField (PBD2, 0x19, TPPA)
                            CreateWordField (PBD2, 0x1B, TPPD)
                            CreateWordField (PBD2, 0x1D, MAGA)
                            CreateWordField (PBD2, 0x1F, MAGD)
                            CreateWordField (PBD2, 0x21, MIGA)
                            CreateWordField (PBD2, 0x23, MIGD)
                            CreateDWordField (PBD2, 0x25, DROP)
                            CreateField (Arg3, 0x28, 0x02, NIGS)

                            If ((ToInteger (NIGS) == Zero))
                            {
                                TGPA = ACBT
                                TGPD = DCBT
                                PC01 = Zero
                                PC02 = (DBAC | (DBDC << One))
                                TPPA = ATPP
                                TPPD = DTPP
                                MAGA = AMAT
                                MIGA = AMIT
                                DROP = DROS
                            }
                            Else
                            {
                                TGPA = Zero
                                TGPD = Zero
                                PC01 = Zero
                                PC02 = Zero
                                TPPA = Zero
                                TPPD = Zero
                                MAGA = Zero
                                MIGA = Zero
                                MAGD = Zero
                                MIGD = Zero
                            }
                            Return (PBD2)
                        }
                        Case (0x03)
                        {
                            Return (Buffer (0x3D)
                            {
                                0x11, 0x04, 0x13, 0x03, 0x00, 0xFF, 0x00, 0x28,
                                0x2D, 0x2D, 0x33, 0x33, 0x39, 0x39, 0x3F, 0x3F,
                                0x45, 0x42, 0x4B, 0x46, 0x50, 0xFF, 0xFF, 0x05,
                                0xFF, 0x00, 0x3C, 0x41, 0x41, 0x46, 0x46, 0x4B,
                                0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                                0xFF, 0xFF, 0x02, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                                0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                                0x00, 0x30, 0x34, 0x34, 0x3A
                            })
                        }
                        Case (0x04)
                        {
                            Return (Buffer (0x32)
                            {
                                0x11, 0x04, 0x2E, 0x01, 0x05, 0x00, 0x01, 0x02,
                                0x03, 0x04, 0x03, 0x01, 0x02, 0x03, 0x00, 0x02,
                                0x03, 0x04, 0x00, 0x02, 0x03, 0x04, 0x00, 0x02,
                                0x03, 0x04, 0x00, 0x02, 0x03, 0x04, 0x00, 0x02,
                                0x03, 0x04, 0x01, 0x02, 0x03, 0x04, 0x02, 0x02,
                                0x03, 0x04, 0x03, 0x03, 0x03, 0x04, 0x04, 0x04,
                                0x04, 0x04
                            })
                        }
                    }
                    Return (0x80000002)
                }
                Return (Buffer (One) { 0x00 })
            }
        }
    }
}
